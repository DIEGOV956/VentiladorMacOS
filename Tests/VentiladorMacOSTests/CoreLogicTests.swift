import XCTest
import CryptoKit
@testable import VentiladorMacOS
@testable import VentiladorSMCCore
@testable import VentiladorXPCProtocol
@testable import VentiladorUpdateCore

final class CoreLogicTests: XCTestCase {
    func testFanPercentageIsClamped() {
        var fan = Fan(
            id: 0,
            name: "Test",
            actualRPM: 500,
            minimumRPM: 1_000,
            maximumRPM: 5_000,
            targetRPM: nil,
            mode: .auto
        )

        XCTAssertEqual(fan.speedPercentage, 0)
        fan.actualRPM = 6_000
        XCTAssertEqual(fan.speedPercentage, 1)
        fan.actualRPM = 3_000
        XCTAssertEqual(fan.speedPercentage, 0.5, accuracy: 0.000_001)

        fan.actualRPM = .nan
        XCTAssertEqual(fan.speedPercentage, 0)
        XCTAssertEqual(fan.controlBaselineRPM, fan.minimumRPM)
    }

    func testMenuBarPresentationSummarizesModesAndTemperatures() {
        let automaticFans = [
            Fan(
                id: 0,
                name: "Left",
                actualRPM: 0,
                minimumRPM: 2_000,
                maximumRPM: 6_000,
                targetRPM: nil,
                mode: .auto
            ),
            Fan(
                id: 1,
                name: "Right",
                actualRPM: 0,
                minimumRPM: 2_000,
                maximumRPM: 6_000,
                targetRPM: nil,
                mode: .auto
            )
        ]
        XCTAssertEqual(
            MenuBarPresentationPolicy.unifiedMode(in: automaticFans),
            .auto
        )

        var mixedFans = automaticFans
        mixedFans[1].mode = .smart
        XCTAssertNil(MenuBarPresentationPolicy.unifiedMode(in: mixedFans))
        XCTAssertNil(MenuBarPresentationPolicy.unifiedMode(in: []))

        var manualFans = automaticFans
        for index in manualFans.indices {
            manualFans[index].mode = .manual
            manualFans[index].targetRPM = 4_000
        }
        XCTAssertEqual(
            MenuBarPresentationPolicy.manualTargetFraction(in: manualFans) ?? -1,
            0.5,
            accuracy: 0.000_001
        )

        let sensors = [
            TemperatureSensor(
                id: "cpu-1",
                name: "CPU Core 1",
                category: .cpu,
                temperature: 50,
                icon: "cpu"
            ),
            TemperatureSensor(
                id: "cpu-2",
                name: "CPU Core 2",
                category: .cpu,
                temperature: 60,
                icon: "cpu"
            ),
            TemperatureSensor(
                id: "gpu",
                name: "GPU",
                category: .gpu,
                temperature: 58,
                icon: "personalhotspot"
            ),
            TemperatureSensor(
                id: "battery-1",
                name: "Battery Main",
                category: .battery,
                temperature: 32,
                icon: "battery.100"
            ),
            TemperatureSensor(
                id: "invalid-ssd",
                name: "SSD",
                category: .ssd,
                temperature: .nan,
                icon: "internaldrive"
            )
        ]
        let metrics = MenuBarPresentationPolicy.temperatureMetrics(from: sensors)
        XCTAssertEqual(metrics.map(\.category), [.cpu, .gpu, .battery])
        XCTAssertEqual(metrics[0].temperature, 55, accuracy: 0.000_001)
        XCTAssertEqual(metrics[1].temperature, 58, accuracy: 0.000_001)
        XCTAssertEqual(metrics[2].temperature, 32, accuracy: 0.000_001)
    }

    func testPhysicalMapKeepsBatteryAndAmbientSeparated() {
        for width in [650.0, 900.0, 1_280.0, 1_600.0] {
            let componentWidth = min(max(width * 0.135, 104), 150)
            let layout = MotherboardBottomRowLayout(
                availableWidth: width,
                componentWidth: componentWidth,
                hasAmbient: true
            )

            XCTAssertGreaterThanOrEqual(
                layout.horizontalGap(toAmbientWithWidth: componentWidth) ?? -1,
                24
            )
        }

        let withoutAmbient = MotherboardBottomRowLayout(
            availableWidth: 900,
            componentWidth: 121.5,
            hasAmbient: false
        )
        XCTAssertNil(withoutAmbient.ambientCenterX)
        XCTAssertEqual(withoutAmbient.batteryCenterX, 450, accuracy: 0.000_001)
    }

    func testSMCValidationRejectsMalformedInput() {
        XCTAssertTrue(SMCKit.isValidFanIndex(0))
        XCTAssertTrue(SMCKit.isValidFanIndex(9))
        XCTAssertFalse(SMCKit.isValidFanIndex(-1))
        XCTAssertFalse(SMCKit.isValidFanIndex(10))

        XCTAssertTrue(SMCKit.isValidFanSpeed(2_500))
        XCTAssertFalse(SMCKit.isValidFanSpeed(.nan))
        XCTAssertFalse(SMCKit.isValidFanSpeed(.infinity))
        XCTAssertFalse(SMCKit.isValidFanSpeed(-1))
        XCTAssertFalse(SMCKit.isValidFanSpeed(20_000))
    }

    func testThermalHeadroomRemainsNormalized() {
        XCTAssertEqual(ThermalHeadroom.fraction(for: 40), 1, accuracy: 0.000_001)
        XCTAssertEqual(ThermalHeadroom.fraction(for: 96), 0, accuracy: 0.000_001)
        XCTAssertEqual(ThermalHeadroom.fraction(for: 150), 0, accuracy: 0.000_001)
        XCTAssertEqual(ThermalHeadroom.fraction(for: .nan), 0)
        XCTAssertNil(ThermalHeadroom.alertMessage(for: .infinity))
    }

    func testLinearForecastDetectsConsistentHeating() {
        let now = Date()
        let history = (0..<8).map { index in
            (
                date: now.addingTimeInterval(Double(index - 7) * 5),
                temperature: 50 + Double(index)
            )
        }

        let prediction = LinearRegressionForecaster.predict(
            history: history,
            secondsAhead: 30,
            minR2: 0.9
        )

        XCTAssertNotNil(prediction)
        XCTAssertGreaterThan(prediction?.predictedTemp ?? 0, history.last?.temperature ?? 0)
        XCTAssertGreaterThan(prediction?.r2 ?? 0, 0.99)
    }

    func testLinearForecastIgnoresInvalidSamplesAndInputOrder() {
        let now = Date()
        var history = (0..<8).map { index in
            (
                date: now.addingTimeInterval(Double(index - 7) * 5),
                temperature: 50 + Double(index)
            )
        }
        history.append((date: now.addingTimeInterval(-2), temperature: .nan))
        history.reverse()

        let prediction = LinearRegressionForecaster.predict(
            history: history,
            secondsAhead: 30,
            minR2: 0.9
        )

        XCTAssertNotNil(prediction)
        XCTAssertGreaterThan(prediction?.predictedTemp ?? 0, 57)
        XCTAssertGreaterThan(prediction?.r2 ?? 0, 0.99)
        XCTAssertNil(LinearRegressionForecaster.predict(
            history: history,
            secondsAhead: .infinity
        ))
    }

    func testThermalEmergencyOverridesBatteryLimits() {
        let budget = ThermalBudgetManager.calculate(
            batteryLevel: 0.05,
            isCharging: false,
            currentTemp: 90
        )

        XCTAssertEqual(budget.maxRPMFraction, 1)
        XCTAssertEqual(budget.preRampFraction, 1)
        XCTAssertLessThan(budget.comfortTempOffset, 0)

        let invalidSensorBudget = ThermalBudgetManager.calculate(
            batteryLevel: .nan,
            isCharging: false,
            currentTemp: .nan
        )
        XCTAssertEqual(invalidSensorBudget.maxRPMFraction, 1)
    }

    func testOnlineRegressorLearnsFromObservedSessions() throws {
        let features = OnlineThermalRegressor.features(
            startTemperature: 58,
            cpuUsage: 0.82,
            expectedDuration: 120,
            hourOfDay: 18
        )
        var model = OnlineThermalRegressor()
        let initialError = abs(model.predictCelsius(features: features) - 84)

        for _ in 0..<24 {
            model.train(features: features, observedPeakCelsius: 84)
        }

        let learnedError = abs(model.predictCelsius(features: features) - 84)
        XCTAssertEqual(model.sampleCount, 24)
        XCTAssertLessThan(learnedError, initialError)
        XCTAssertEqual(model.confidence, 1, accuracy: 0.000_001)
        XCTAssertNotNil(model.rootMeanSquaredErrorCelsius)
        XCTAssertNotNil(model.meanAbsoluteErrorCelsius)
        XCTAssertNotNil(model.signedBiasCelsius)
        XCTAssertGreaterThan(model.validatedConfidence, 0)

        let roundTrip = try JSONDecoder().decode(
            OnlineThermalRegressor.self,
            from: JSONEncoder().encode(model)
        )
        XCTAssertEqual(roundTrip.sampleCount, model.sampleCount)
        XCTAssertEqual(
            roundTrip.predictCelsius(features: features),
            model.predictCelsius(features: features),
            accuracy: 0.000_001
        )
    }

    func testPrivilegedControlContractUsesBoundedWatchdog() {
        XCTAssertEqual(
            FanControlXPC.machServiceName,
            "com.teamstat.VentiladorMacOS.helper"
        )
        XCTAssertGreaterThanOrEqual(FanControlXPC.watchdogTimeout, 5)
        XCTAssertLessThanOrEqual(FanControlXPC.watchdogTimeout, 30)
        XCTAssertGreaterThan(
            FanControlXPC.controlOperationTimeout,
            SMCKit.manualModeUnlockTimeout
        )
        XCTAssertGreaterThanOrEqual(FanControlXPC.helperSchemaVersion, 9)
        XCTAssertGreaterThanOrEqual(PowerTransitionSafetyPolicy.defaultWindow, 3)
        XCTAssertLessThanOrEqual(PowerTransitionSafetyPolicy.defaultWindow, 15)
    }

    func testWatchdogFailsSafeOnlyAfterTimeout() {
        let now = Date()
        XCTAssertFalse(FanWatchdogPolicy.shouldRestoreAutomatic(
            manualFanCount: 0,
            lastHeartbeat: now.addingTimeInterval(-60),
            now: now
        ))
        XCTAssertFalse(FanWatchdogPolicy.shouldRestoreAutomatic(
            manualFanCount: 2,
            lastHeartbeat: now.addingTimeInterval(-5),
            now: now,
            timeout: 12
        ))
        XCTAssertTrue(FanWatchdogPolicy.shouldRestoreAutomatic(
            manualFanCount: 1,
            lastHeartbeat: now.addingTimeInterval(-13),
            now: now,
            timeout: 12
        ))
    }

    func testWatchdogMonotonicElapsedPolicyRejectsInvalidDurations() {
        XCTAssertFalse(FanWatchdogPolicy.shouldRestoreAutomatic(
            manualFanCount: 1,
            elapsed: -1
        ))
        XCTAssertFalse(FanWatchdogPolicy.shouldRestoreAutomatic(
            manualFanCount: 1,
            elapsed: .nan
        ))
        XCTAssertFalse(FanWatchdogPolicy.shouldRestoreAutomatic(
            manualFanCount: 1,
            elapsed: 12
        ))
        XCTAssertTrue(FanWatchdogPolicy.shouldRestoreAutomatic(
            manualFanCount: 1,
            elapsed: 12.001
        ))
    }

    func testPowerTransitionSafetyWindowIsBoundedAndFailSafe() {
        XCTAssertEqual(
            PowerTransitionSafetyPolicy.normalizedWindow(.nan),
            PowerTransitionSafetyPolicy.defaultWindow
        )
        XCTAssertEqual(
            PowerTransitionSafetyPolicy.normalizedWindow(0),
            PowerTransitionSafetyPolicy.minimumWindow
        )
        XCTAssertEqual(
            PowerTransitionSafetyPolicy.normalizedWindow(60),
            PowerTransitionSafetyPolicy.maximumWindow
        )
        XCTAssertEqual(PowerTransitionSafetyPolicy.normalizedWindow(7), 7)
        XCTAssertTrue(PowerTransitionSafetyPolicy.isActive(remainingSeconds: 0.001))
        XCTAssertFalse(PowerTransitionSafetyPolicy.isActive(remainingSeconds: 0))
        XCTAssertFalse(PowerTransitionSafetyPolicy.isActive(remainingSeconds: .infinity))
    }

    func testLeaseStatusRoundTripsForReconciliation() throws {
        let original = FanControlLeaseStatus(
            controlGeneration: 42,
            manualFanIndices: [0, 1],
            watchdogResetCount: 3,
            powerTransitionSafetyActive: true,
            powerTransitionSafetyRemainingSeconds: 4.5
        )
        let decoded = try JSONDecoder().decode(
            FanControlLeaseStatus.self,
            from: JSONEncoder().encode(original)
        )
        XCTAssertEqual(decoded, original)
    }

    func testPrivilegedHelperBundleLayoutRejectsUnexpectedPaths() {
        let valid = URL(fileURLWithPath:
            "/Applications/Nombre personalizado.app/Contents/Library/HelperTools/\(FanControlXPC.helperIdentifier)"
        )
        XCTAssertEqual(
            FanControlBundleLayout.mainExecutableURL(forHelperExecutable: valid)?.path,
            "/Applications/Nombre personalizado.app/Contents/MacOS/VentiladorMacOS"
        )

        let misplaced = URL(fileURLWithPath: "/tmp/HelperTools/\(FanControlXPC.helperIdentifier)")
        XCTAssertNil(FanControlBundleLayout.mainExecutableURL(forHelperExecutable: misplaced))

        let impersonator = URL(fileURLWithPath:
            "/Applications/VentiladorMacOS.app/Contents/Library/HelperTools/otro.helper"
        )
        XCTAssertNil(FanControlBundleLayout.mainExecutableURL(forHelperExecutable: impersonator))
    }

    func testPrivilegedClientIdentityRequiresExactPathHashAndUser() {
        let expectedHash = Data([0x10, 0x20, 0x30])
        let expectedPath = "/Applications/VentiladorMacOS.app/Contents/MacOS/VentiladorMacOS"
        let authorize: (String, Data, UInt32) -> Bool = { path, hash, user in
            FanControlClientIdentityPolicy.isAuthorized(
                clientIdentifier: FanControlXPC.mainAppIdentifier,
                clientTeamIdentifier: nil,
                clientPath: path,
                clientCDHash: hash,
                clientUserIdentifier: user,
                expectedIdentifier: FanControlXPC.mainAppIdentifier,
                expectedTeamIdentifier: nil,
                expectedPath: expectedPath,
                expectedCDHash: expectedHash,
                expectedUserIdentifier: 501
            )
        }

        XCTAssertTrue(authorize(expectedPath, expectedHash, 501))
        XCTAssertFalse(authorize("/tmp/VentiladorMacOS", expectedHash, 501))
        XCTAssertFalse(authorize(expectedPath, Data([0x99]), 501))
        XCTAssertFalse(authorize(expectedPath, expectedHash, 502))
        XCTAssertFalse(authorize(expectedPath, expectedHash, 0))
    }

    func testAutomaticFanStateRequiresVerifiedReadBack() {
        XCTAssertTrue(FanAutomaticStatePolicy.isVerifiedAutomatic(
            observedMode: 0,
            observedForceBit: false
        ))
        XCTAssertTrue(FanAutomaticStatePolicy.isVerifiedAutomatic(
            observedMode: 3,
            observedForceBit: nil
        ))
        XCTAssertFalse(FanAutomaticStatePolicy.isVerifiedAutomatic(
            observedMode: 1,
            observedForceBit: false
        ))
        XCTAssertFalse(FanAutomaticStatePolicy.isVerifiedAutomatic(
            observedMode: 0,
            observedForceBit: true
        ))
        XCTAssertFalse(FanAutomaticStatePolicy.isVerifiedAutomatic(
            observedMode: nil,
            observedForceBit: nil
        ))
    }

    func testSingleFlightGateCoalescesOverlappingPolls() {
        var gate = SingleFlightGate()
        XCTAssertTrue(gate.begin())
        XCTAssertFalse(gate.begin())
        gate.end()
        XCTAssertTrue(gate.begin())
    }

    func testControlRetryPolicyBacksOffAndCaps() {
        XCTAssertEqual(ControlRetryPolicy.delay(afterConsecutiveFailures: 0), 0)
        XCTAssertEqual(ControlRetryPolicy.delay(afterConsecutiveFailures: 1), 0.5)
        XCTAssertEqual(ControlRetryPolicy.delay(afterConsecutiveFailures: 4), 5)
        XCTAssertEqual(ControlRetryPolicy.delay(afterConsecutiveFailures: 100), 30)
        XCTAssertFalse(ControlRetryPolicy.shouldShowRestrictedState(afterConsecutiveFailures: 2))
        XCTAssertTrue(ControlRetryPolicy.shouldShowRestrictedState(afterConsecutiveFailures: 3))
    }

    func testTelemetryPublicationPolicyFiltersSensorNoise() {
        XCTAssertFalse(TelemetryPublicationPolicy.shouldPublishFanRPM(
            previous: 2_000,
            next: 2_010
        ))
        XCTAssertTrue(TelemetryPublicationPolicy.shouldPublishFanRPM(
            previous: 2_000,
            next: 2_015
        ))
        XCTAssertTrue(TelemetryPublicationPolicy.shouldPublishFanRPM(
            previous: 0,
            next: 1
        ))

        XCTAssertFalse(TelemetryPublicationPolicy.shouldPublishTemperature(
            previous: 55,
            next: 55.1
        ))
        XCTAssertTrue(TelemetryPublicationPolicy.shouldPublishTemperature(
            previous: 55,
            next: 55.2
        ))
        XCTAssertFalse(TelemetryPublicationPolicy.shouldPublishTemperature(
            previous: 55,
            next: .nan
        ))
    }

    func testProcessCPUUsagePolicyUsesMeasuredCPUTime() {
        XCTAssertEqual(
            ProcessCPUUsagePolicy.fraction(
                previousTicks: 1_000_000_000,
                currentTicks: 2_000_000_000,
                elapsed: 2,
                nanosecondsPerTick: 1
            ),
            0.5,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            ProcessCPUUsagePolicy.fraction(
                previousTicks: 2_000_000_000,
                currentTicks: 1_000_000_000,
                elapsed: 2,
                nanosecondsPerTick: 1
            ),
            0
        )
        XCTAssertTrue(ProcessCPUUsagePolicy.isHeavy(
            cpuFraction: 0.10,
            isWatchedApp: true
        ))
        XCTAssertFalse(ProcessCPUUsagePolicy.isHeavy(
            cpuFraction: 0.10,
            isWatchedApp: false
        ))
        XCTAssertTrue(ProcessCPUUsagePolicy.isHeavy(
            cpuFraction: 0.35,
            isWatchedApp: false
        ))
        XCTAssertEqual(
            ProcessCPUUsagePolicy.smoothed(previous: 0, measurement: 1),
            0.5,
            accuracy: 0.000_001
        )
        XCTAssertTrue(ProcessCPUUsagePolicy.isHeavy(
            cpuFraction: 0.26,
            isWatchedApp: false,
            wasHeavy: true
        ))
        XCTAssertFalse(ProcessCPUUsagePolicy.isHeavy(
            cpuFraction: 0.24,
            isWatchedApp: false,
            wasHeavy: true
        ))
        XCTAssertTrue(ProcessCPUUsagePolicy.isHeavy(
            cpuFraction: 0.08,
            isWatchedApp: true,
            wasHeavy: true
        ))
    }

    func testPredictiveCoolingPolicyRespectsPhysicalBoundsAndBudget() {
        XCTAssertEqual(
            PredictiveCoolingPolicy.clampedRPM(
                1_826,
                minimumRPM: 2_317,
                maximumRPM: 6_800
            ),
            2_317
        )
        XCTAssertEqual(
            PredictiveCoolingPolicy.clampedRPM(
                9_000,
                minimumRPM: 2_317,
                maximumRPM: 6_800
            ),
            6_800
        )
        XCTAssertEqual(
            PredictiveCoolingPolicy.budgetedRPM(
                4_000,
                minimumRPM: 2_000,
                maximumRPM: 6_000,
                budgetFraction: 0.5
            ),
            3_000
        )
        XCTAssertEqual(
            PredictiveCoolingPolicy.budgetedRPM(
                4_000,
                minimumRPM: 2_000,
                maximumRPM: 6_000,
                budgetFraction: 0
            ),
            2_000
        )
    }

    func testPIDPerformanceRequiresEnoughEvidence() {
        let tracker = PIDPerformanceTracker()
        XCTAssertFalse(tracker.hasSufficientData)
        XCTAssertEqual(tracker.performanceScore, 0)
        XCTAssertEqual(tracker.statusDescription, "Datos insuficientes")

        tracker.totalCycles = PIDPerformanceTracker.minimumEvaluatedCycles
        XCTAssertTrue(tracker.hasSufficientData)
        XCTAssertEqual(tracker.performanceScore, 1)
        XCTAssertEqual(tracker.statusDescription, "Excelente")
    }

    func testPersistentHistoryQuarantinesMalformedFileAndRecovers() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VentiladorHistoryTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let fileURL = directory.appendingPathComponent("thermal_history.csv")
        try Data("not,a,valid,header\n".utf8).write(to: fileURL)
        let store = PersistentThermalHistory(fileURL: fileURL)
        let fan = Fan(
            id: 0,
            name: "Test",
            actualRPM: 2_000,
            minimumRPM: 1_500,
            maximumRPM: 6_000,
            targetRPM: nil,
            mode: .auto
        )
        try await store.append(PersistentThermalSnapshot(
            timestamp: Date(),
            composite: 52,
            maximum: 60,
            categoryTemperatures: [.cpu: 60],
            fans: [fan]
        ))

        let recovered = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertTrue(recovered.hasPrefix("timestamp,composite_c,max_c,"))
        let quarantined = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .contains { $0.hasPrefix("thermal_history.corrupt-") }
        XCTAssertTrue(quarantined)
    }

    func testFanCurveInterpolatesAndClamps() {
        let points = [
            ThermalCurvePoint(temperature: 40, fanFraction: 0.1),
            ThermalCurvePoint(temperature: 60, fanFraction: 0.5),
            ThermalCurvePoint(temperature: 80, fanFraction: 1)
        ]
        XCTAssertEqual(FanCurveInterpolator.fraction(at: 20, points: points), 0.1)
        XCTAssertEqual(FanCurveInterpolator.fraction(at: 50, points: points) ?? -1, 0.3, accuracy: 0.000_001)
        XCTAssertEqual(FanCurveInterpolator.fraction(at: 100, points: points), 1)
        XCTAssertNil(FanCurveInterpolator.fraction(at: .nan, points: points))

        var duplicateLow = ThermalCurvePoint(temperature: 60, fanFraction: 0.2)
        var duplicateHigh = ThermalCurvePoint(temperature: 60, fanFraction: 0.8)
        duplicateLow.fanFraction = -1
        duplicateHigh.fanFraction = 2
        XCTAssertEqual(
            FanCurveInterpolator.fraction(
                at: 60,
                points: [duplicateLow, duplicateHigh]
            ),
            1
        )
    }

    func testRulesPreferTheMostProtectiveSensor() {
        let profile = FanControlProfile(
            name: "Test",
            rules: [
                SensorFanRule(
                    name: "CPU",
                    source: .category,
                    sourceID: SensorCategory.cpu.rawValue,
                    curve: [.init(temperature: 40, fanFraction: 0), .init(temperature: 80, fanFraction: 1)]
                ),
                SensorFanRule(
                    name: "GPU",
                    source: .category,
                    sourceID: SensorCategory.gpu.rawValue,
                    curve: [.init(temperature: 40, fanFraction: 0), .init(temperature: 80, fanFraction: 1)]
                )
            ],
            minimumFraction: 0,
            maximumFraction: 1,
            isBuiltIn: false
        )
        let sensors = [
            TemperatureSensor(id: "cpu", name: "CPU", category: .cpu, temperature: 60, icon: "cpu"),
            TemperatureSensor(id: "gpu", name: "GPU", category: .gpu, temperature: 72, icon: "gpu")
        ]
        XCTAssertEqual(
            profile.targetFraction(sensors: sensors, compositeTemperature: 55) ?? -1,
            0.8,
            accuracy: 0.000_001
        )
    }

    func testFixedSpeedProfileTargeting() {
        let profile = FanControlProfile(
            name: "Fixed 3000 RPM",
            fixedSpeedRPM: 3000
        )
        XCTAssertEqual(profile.fixedSpeedRPM, 3000)
        XCTAssertEqual(profile.activationMode, .manual)
        XCTAssertNil(profile.targetFraction(sensors: [], compositeTemperature: 50))

        let adaptive = FanControlProfile(
            name: "Adaptive",
            rules: []
        )
        XCTAssertEqual(adaptive.activationMode, .smart)
    }

    func testSignedUpdateRejectsTampering() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        var manifest = SignedUpdateManifest(
            version: "3.0.1",
            build: 301,
            minimumOS: 26,
            downloadURL: "https://example.com/VentiladorMacOS.dmg",
            sha256: String(repeating: "a", count: 64),
            releaseNotes: "Security update",
            publishedAt: "2026-07-15T20:00:00Z"
        )
        try manifest.sign(privateKeyData: privateKey.rawRepresentation)
        let publicKey = privateKey.publicKey.rawRepresentation.base64EncodedString()
        XCTAssertTrue(manifest.verify(publicKeyBase64: publicKey))
        manifest.sha256 = String(repeating: "b", count: 64)
        XCTAssertFalse(manifest.verify(publicKeyBase64: publicKey))
    }

    func testVersionComparisonIsNumeric() {
        XCTAssertTrue(UpdateVersionComparator.isNewer("3.0.10", than: "3.0.2"))
        XCTAssertFalse(UpdateVersionComparator.isNewer("3.0", than: "3.0.0"))
        XCTAssertFalse(UpdateVersionComparator.isNewer("2.9.9", than: "3.0.0"))
        XCTAssertFalse(UpdateVersionComparator.isNewer("3..1", than: "3.0.0"))
        XCTAssertFalse(UpdateVersionComparator.isNewer("3.1-beta", than: "3.0.0"))
        XCTAssertFalse(UpdateVersionComparator.isValid("３.1"))
        XCTAssertTrue(UpdateVersionComparator.isValid("3.1.0"))
        XCTAssertTrue(UpdateVersionComparator.isNewer(
            "3.0.0",
            build: 301,
            than: "3.0",
            build: 300
        ))
        XCTAssertFalse(UpdateVersionComparator.isNewer(
            "3.0.0",
            build: 299,
            than: "3.0",
            build: 300
        ))
    }

    func testAppleSiliconMatrixRecognizesChips() {
        for generation in AppleSiliconGeneration.allCases where generation != .unknown && generation != .mSeries {
            XCTAssertEqual(
                AppleSiliconGeneration.detect(from: "Apple \(generation.rawValue) Max"),
                generation
            )
        }
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Apple A18 Pro"), .a18Pro)
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Apple M6"), .m6)
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Apple M7"), .m7)
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Apple M8 Pro"), .mSeries)
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Apple M9 Ultra"), .mSeries)
    }

    func testStoppedFanStateIsExplicit() {
        let stopped = Fan(
            id: 0,
            name: "Izquierdo",
            actualRPM: 0,
            minimumRPM: 2_000,
            maximumRPM: 6_800,
            targetRPM: nil,
            mode: .auto
        )
        XCTAssertTrue(stopped.isStopped)
        XCTAssertEqual(stopped.controlBaselineRPM, stopped.minimumRPM)
    }

    func testAgreementDisclosureCoversPrivilegedControlAndLocalLearning() {
        let agreement = UserAgreement.sections.map(\.body).joined(separator: " ")
        XCTAssertTrue(agreement.contains("SMAppService"))
        XCTAssertTrue(agreement.contains("XPC"))
        XCTAssertTrue(agreement.contains("watchdog"))
        XCTAssertTrue(agreement.contains("regresión online"))
        XCTAssertTrue(agreement.contains("llavero"))
        XCTAssertFalse(UserAgreement.version.isEmpty)
    }

    func testLanguageLocalizationAndDynamicSwitching() {
        let manager = LanguageManager.shared

        // Test Spanish (fallback/native)
        manager.selectedLanguage = .es
        XCTAssertEqual("General".localized, "General")
        XCTAssertEqual("Ajustes".localized, "Ajustes")
        XCTAssertEqual("Objetivo: %d RPM".localized(3000), "Objetivo: 3000 RPM")

        // Test English (translation)
        manager.selectedLanguage = .en
        XCTAssertEqual("General".localized, "General")
        XCTAssertEqual("Ajustes".localized, "Settings")
        XCTAssertEqual("Mixto".localized, "Mixed")
        XCTAssertEqual("Objetivo: %d RPM".localized(3000), "Target: 3000 RPM")

        // Test Chinese (translation)
        manager.selectedLanguage = .zh
        XCTAssertEqual("Ajustes".localized, "设置")
        XCTAssertEqual("Silencioso".localized, "静音")
        XCTAssertEqual("Manual".localized, "手动")
        XCTAssertEqual("Detenido por macOS".localized, "由 macOS 停止")

        // Test French (translation)
        manager.selectedLanguage = .fr
        XCTAssertEqual("Ajustes".localized, "Réglages")

        // Test German (translation)
        manager.selectedLanguage = .de
        XCTAssertEqual("Ajustes".localized, "Einstellungen")

        // Test Japanese (translation)
        manager.selectedLanguage = .ja
        XCTAssertEqual("Ajustes".localized, "設定")

        // Reset to automatic
        manager.selectedLanguage = .auto
    }
}
