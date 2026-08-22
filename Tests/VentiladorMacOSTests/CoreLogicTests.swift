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
        XCTAssertEqual(metrics[0].temperature, 60, accuracy: 0.000_001)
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
            XCTAssertEqual(
                layout.batteryCenterX + (layout.ambientCenterX ?? 0),
                width,
                accuracy: 0.000_001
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

    func testPhysicalMapUsesMirroredHorizontalAnchors() {
        XCTAssertEqual(MotherboardNodeGrid.leftFanX + MotherboardNodeGrid.rightFanX, 1, accuracy: 0.000_001)
        XCTAssertEqual(MotherboardNodeGrid.memoryX + MotherboardNodeGrid.ssdX, 1, accuracy: 0.000_001)
        XCTAssertEqual(MotherboardNodeGrid.cpuX + MotherboardNodeGrid.gpuX, 1, accuracy: 0.000_001)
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

    func testHottestSensorDrivesControlAndCategoryPresentation() {
        XCTAssertEqual(
            ThermalSignalPolicy.controlTemperature(composite: 61, maximum: 103),
            103
        )
        XCTAssertEqual(
            ThermalSignalPolicy.representativeTemperature(
                category: .cpu,
                values: [55, 62, 101]
            ),
            101
        )
        XCTAssertEqual(
            ThermalSignalPolicy.representativeTemperature(
                category: .battery,
                values: [31, 33, 35]
            ),
            33
        )
        XCTAssertNil(ThermalSignalPolicy.representativeTemperature(
            category: .ssd,
            values: [.nan, 0]
        ))
    }

    func testHistoryDownsamplingPreservesBriefThermalPeak() {
        let now = Date()
        let points = (0..<1_000).map { index in
            TemperatureDataPoint(
                timestamp: now.addingTimeInterval(Double(index)),
                sensorId: ThermalHistorySeriesID.maximum,
                temperature: index == 517 ? 103 : 60 + sin(Double(index) / 20)
            )
        }
        let reduced = ThermalHistoryDownsampler.preservingExtrema(
            points,
            maximumPointsPerSeries: 120
        )

        XCTAssertLessThanOrEqual(reduced.count, 120)
        XCTAssertEqual(reduced.map(\.temperature).max(), 103)
    }

    func testEmergencyFanRampDoesNotDelayCooling() {
        XCTAssertEqual(
            FanRampPolicy.nextRPM(
                current: 2_300,
                target: 6_800,
                controlTemperature: 100,
                normalStepUp: 300,
                normalStepDown: 400,
                interval: 2
            ),
            6_800
        )
        XCTAssertEqual(
            FanRampPolicy.nextRPM(
                current: 2_300,
                target: 6_800,
                controlTemperature: 70,
                normalStepUp: 300,
                normalStepDown: 400,
                interval: 2
            ),
            2_900
        )
        XCTAssertEqual(
            FanTargetSafetyPolicy.protectedManualTarget(
                requestedRPM: 2_300,
                controlTemperature: 100,
                minimumRPM: 2_300,
                maximumRPM: 6_800
            ),
            6_800
        )
    }

    func testHistoricalContextRecognizesIntenseUse() {
        let context = ThermalHistoryIntelligencePolicy.analyze(
            maximumTemperatures: Array(repeating: 92, count: 90) +
                [98, 99, 100, 101, 102, 103, 104, 104, 105, 105]
        )
        XCTAssertEqual(context.peakTemperature, 105)
        XCTAssertGreaterThanOrEqual(context.percentile95, 98)
        XCTAssertGreaterThan(context.riskScore, 0.9)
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

    func testContinuousLearningCreatesBoundedObservationWindows() {
        XCTAssertFalse(AdaptiveObservationPolicy.shouldCheckpoint(duration: 299.9))
        XCTAssertTrue(AdaptiveObservationPolicy.shouldCheckpoint(duration: 300))
        XCTAssertEqual(
            AdaptiveObservationPolicy.progressToNextCheckpoint(duration: 150),
            0.5,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            AdaptiveObservationPolicy.progressToNextCheckpoint(duration: 600),
            1,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            AdaptiveObservationPolicy.progressToNextCheckpoint(duration: .nan),
            0
        )

        let activity = AdaptiveLearningActivity(
            appNames: ["ChatGPT"],
            longestObservationDuration: 180,
            progressToNextCheckpoint: 0.6
        )
        XCTAssertTrue(activity.isObserving)
        XCTAssertEqual(activity.secondsUntilNextCheckpoint, 120)
        XCTAssertFalse(AdaptiveLearningActivity.idle.isObserving)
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
        XCTAssertGreaterThanOrEqual(FanControlXPC.helperSchemaVersion, 11)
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

    func testProcessTreeInspectionKeepsTranslationLayerChildrenVisible() {
        XCTAssertTrue(ProcessTreeInspectionPolicy.shouldInspectChildren(
            isWatched: false,
            isPresentationActive: false,
            rootCPUFraction: 0,
            bundleID: "com.codeweavers.CrossOver",
            localizedName: "CrossOver"
        ))
        XCTAssertTrue(ProcessTreeInspectionPolicy.isTranslationLayer(
            bundleID: "com.codeweavers.CrossOver.wineloader",
            localizedName: nil
        ))
        XCTAssertEqual(
            ProcessTreeInspectionPolicy.maximumChildCount(
                isWatched: false,
                bundleID: "com.isaacmarovitz.Whisky",
                localizedName: "Whisky"
            ),
            128
        )
        XCTAssertFalse(ProcessTreeInspectionPolicy.shouldInspectChildren(
            isWatched: false,
            isPresentationActive: false,
            rootCPUFraction: 0,
            bundleID: "com.apple.Safari",
            localizedName: "Safari"
        ))
    }

    @MainActor
    func testProcessMonitorAcceptsInitialBatteryState() {
        let monitor = ProcessMonitorService(
            automaticallyStarts: false,
            initialBatteryPowered: true
        )
        XCTAssertTrue(monitor.isBatteryPowered)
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

    func testPersistentHistoryReloadsRecordedPeak() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VentiladorHistoryRead-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = PersistentThermalHistory(
            fileURL: directory.appendingPathComponent("thermal_history.csv")
        )
        let now = Date()
        for (offset, maximum) in [68.0, 103.0, 72.0].enumerated() {
            try await store.append(PersistentThermalSnapshot(
                timestamp: now.addingTimeInterval(Double(offset)),
                composite: 61,
                maximum: maximum,
                categoryTemperatures: [.cpu: maximum],
                fans: []
            ))
        }

        let records = try await store.recentRecords(
            since: now.addingTimeInterval(-1),
            limit: 10
        )
        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(records.map(\.maximum).max(), 103)
        XCTAssertEqual(records[1].categoryTemperatures[.cpu], 103)
    }

    func testSupportPackageKeepsEveryExportedFilePrivate() async throws {
        let fileManager = FileManager.default
        let workspace = fileManager.temporaryDirectory
            .appendingPathComponent("VentiladorSupportPermissions-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workspace) }

        let history = PersistentThermalHistory(
            fileURL: workspace.appendingPathComponent("source-history.csv")
        )
        let report = SupportDiagnosticReport(
            schemaVersion: 1,
            generatedAt: Date(),
            appVersion: "test",
            buildNumber: "0",
            compatibility: SystemCompatibilityReport(
                modelIdentifier: "TestMac",
                cpuBrand: "Apple M",
                chipGeneration: .mSeries,
                osVersion: "test",
                osMajorVersion: 27,
                isSupportedOS: true,
                isSupportedArchitecture: true,
                status: "test"
            ),
            smcConnected: false,
            fanControlAuthorized: false,
            helperStatus: "test",
            helperDiagnostics: nil,
            fans: [],
            sensors: [],
            selectedProfile: "test",
            profileCount: 0,
            predictiveSamples: 0,
            predictiveConfidence: 0,
            predictiveRMSECelsius: nil,
            predictiveMAECelsius: nil,
            predictiveBiasCelsius: nil,
            predictiveValidatedConfidence: 0,
            history: [:]
        )
        let archive = workspace.appendingPathComponent("support.zip")
        try await SupportPackageBuilder.shared.build(
            report: report,
            historyStore: history,
            destination: archive
        )

        let archiveAttributes = try fileManager.attributesOfItem(atPath: archive.path)
        XCTAssertEqual((archiveAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let extracted = workspace.appendingPathComponent("extracted", isDirectory: true)
        try fileManager.createDirectory(at: extracted, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, extracted.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let files = try XCTUnwrap(
            fileManager.enumerator(
                at: extracted,
                includingPropertiesForKeys: [.isRegularFileKey]
            )?.allObjects as? [URL]
        ).filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        XCTAssertEqual(files.count, 3)
        for file in files {
            let attributes = try fileManager.attributesOfItem(atPath: file.path)
            XCTAssertEqual(
                (attributes[.posixPermissions] as? NSNumber)?.intValue,
                0o600,
                "Expected private permissions for \(file.lastPathComponent)"
            )
        }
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
            minimumOS: 27,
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

    func testCompatibilityRequiresMacOS27() {
        XCTAssertFalse(SystemCompatibilityReport.supports(osMajorVersion: 26))
        XCTAssertTrue(SystemCompatibilityReport.supports(osMajorVersion: 27))
        XCTAssertFalse(SystemCompatibilityReport.supports(osMajorVersion: 28))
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
        XCTAssertEqual("Vista".localized, "View")
        XCTAssertEqual("Mixto".localized, "Mixed")
        XCTAssertEqual("Objetivo: %d RPM".localized(3000), "Target: 3000 RPM")
        XCTAssertEqual("%d %% Confianza IA".localized(87), "87% AI confidence")
        XCTAssertEqual("%d pasadas neuronales".localized(261), "261 neural passes")
        XCTAssertEqual("Excelente".localized, "Excellent")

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

        XCTAssertEqual(AppLanguage.allCases.count, 9)

        // Reset to automatic
        manager.selectedLanguage = .auto
    }

    @MainActor
    func testPreviewLearningDataIsDeterministicAndIsolated() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suiteName = "VentiladorMacOSTests.preview.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suiteName)!
        defer {
            try? FileManager.default.removeItem(at: directory)
            preferences.removePersistentDomain(forName: suiteName)
        }

        let engine = AdaptiveLearningEngine(
            storageDirectory: directory,
            preferences: preferences
        )
        engine.pidTracker.criticalCycles = 99
        engine.pidTracker.undershotCycles = 88

        engine.configurePreviewLearningData(now: Date(timeIntervalSince1970: 1_700_000_000))

        XCTAssertEqual(engine.profiledAppCount, 1)
        XCTAssertEqual(engine.totalSessionsLearned, 6)
        XCTAssertEqual(engine.modelSampleCount, 18)
        XCTAssertEqual(engine.neuralConfidencePercent, 100)
        XCTAssertEqual(engine.pidTracker.totalCycles, 240)
        XCTAssertEqual(engine.pidTracker.undershotCycles, 4)
        XCTAssertEqual(engine.pidTracker.criticalCycles, 0)
        XCTAssertEqual(engine.recentEvents.count, 3)
        XCTAssertFalse(engine.recoveredFromBackup)
        XCTAssertNil(engine.persistenceIssue)
    }

    @MainActor
    func testUIPreviewNeverStartsProcessPresentation() {
        let monitor = FanMonitorService(previewMode: true)

        monitor.isDashboardVisible = true

        XCTAssertFalse(monitor.processMonitor.isPresentationActive)
        XCTAssertTrue(monitor.processMonitor.thermalContributors.isEmpty)
        XCTAssertFalse(monitor.processMonitor.heavyProcessDetected)
    }

    @MainActor
    func testPreviewLearningNeverReadsOrWritesPersistentState() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VentiladorPreviewIsolation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let primaryURL = directory.appendingPathComponent("learning_profiles.json")
        let sentinel = Data("private-learning-sentinel".utf8)
        try sentinel.write(to: primaryURL)

        let suiteName = "VentiladorPreviewIsolation-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        preferences.set(false, forKey: "adaptiveLearningEnabled")
        defer { preferences.removePersistentDomain(forName: suiteName) }

        let engine = AdaptiveLearningEngine(
            storageDirectory: directory,
            preferences: preferences,
            persistenceEnabled: false
        )
        XCTAssertTrue(engine.isEnabled)
        XCTAssertNil(engine.persistenceIssue)

        engine.configurePreviewLearningData(now: Date(timeIntervalSince1970: 1_700_000_000))
        engine.isEnabled = false
        engine.resetAll()
        engine.flushPendingSave()

        XCTAssertEqual(try Data(contentsOf: primaryURL), sentinel)
        XCTAssertFalse(FileManager.default.fileExists(atPath: primaryURL.appendingPathExtension("backup").path))
        XCTAssertFalse(preferences.bool(forKey: "adaptiveLearningEnabled"))
    }

    @MainActor
    func testDynamicPollingPolicyIntervals() {
        // 1. Screen Asleep: standard vs low power mode
        let sleepNormal = PollingPolicy.dynamicInterval(
            isScreenAsleep: true,
            isUnderSystemThermalPressure: false,
            isDashboardVisible: false,
            isMenuBarVisible: false,
            hasControlledFans: false,
            isLowPowerModeEnabled: false,
            isBatteryPowered: false,
            isCharging: false,
            heavyProcessDetected: false,
            configuredForegroundInterval: nil
        )
        XCTAssertEqual(sleepNormal, 15.0)

        let sleepLowPowerAuto = PollingPolicy.dynamicInterval(
            isScreenAsleep: true,
            isUnderSystemThermalPressure: false,
            isDashboardVisible: false,
            isMenuBarVisible: false,
            hasControlledFans: false,
            isLowPowerModeEnabled: true,
            isBatteryPowered: true,
            isCharging: false,
            heavyProcessDetected: false,
            configuredForegroundInterval: nil
        )
        XCTAssertEqual(sleepLowPowerAuto, 20.0)

        let sleepControlled = PollingPolicy.dynamicInterval(
            isScreenAsleep: true,
            isUnderSystemThermalPressure: false,
            isDashboardVisible: false,
            isMenuBarVisible: false,
            hasControlledFans: true,
            isLowPowerModeEnabled: true,
            isBatteryPowered: true,
            isCharging: false,
            heavyProcessDetected: false,
            configuredForegroundInterval: nil
        )
        XCTAssertEqual(sleepControlled, 15.0)

        // 2. System Thermal Pressure overrides foreground and background
        let thermalPressure = PollingPolicy.dynamicInterval(
            isScreenAsleep: false,
            isUnderSystemThermalPressure: true,
            isDashboardVisible: false,
            isMenuBarVisible: false,
            hasControlledFans: false,
            isLowPowerModeEnabled: false,
            isBatteryPowered: false,
            isCharging: false,
            heavyProcessDetected: false,
            configuredForegroundInterval: nil
        )
        XCTAssertEqual(thermalPressure, 2.0)

        // 3. Foreground / Dashboard / MenuBar visible
        let foregroundConfigured = PollingPolicy.dynamicInterval(
            isScreenAsleep: false,
            isUnderSystemThermalPressure: false,
            isDashboardVisible: true,
            isMenuBarVisible: false,
            hasControlledFans: false,
            isLowPowerModeEnabled: false,
            isBatteryPowered: false,
            isCharging: false,
            heavyProcessDetected: false,
            configuredForegroundInterval: 3.5
        )
        XCTAssertEqual(foregroundConfigured, 3.5)

        // Clamping foreground: lower than 1.0 clamped to 1.0, higher than 10.0 clamped to 10.0
        let foregroundTooLow = PollingPolicy.dynamicInterval(
            isScreenAsleep: false,
            isUnderSystemThermalPressure: false,
            isDashboardVisible: false,
            isMenuBarVisible: true,
            hasControlledFans: false,
            isLowPowerModeEnabled: false,
            isBatteryPowered: false,
            isCharging: false,
            heavyProcessDetected: false,
            configuredForegroundInterval: 0.2
        )
        XCTAssertEqual(foregroundTooLow, 2.0)

        let foregroundTooHigh = PollingPolicy.dynamicInterval(
            isScreenAsleep: false,
            isUnderSystemThermalPressure: false,
            isDashboardVisible: true,
            isMenuBarVisible: true,
            hasControlledFans: false,
            isLowPowerModeEnabled: false,
            isBatteryPowered: false,
            isCharging: false,
            heavyProcessDetected: false,
            configuredForegroundInterval: 60.0
        )
        XCTAssertEqual(foregroundTooHigh, 10.0)

        // 4. Background with controlled fans
        let bgControlled = PollingPolicy.dynamicInterval(
            isScreenAsleep: false,
            isUnderSystemThermalPressure: false,
            isDashboardVisible: false,
            isMenuBarVisible: false,
            hasControlledFans: true,
            isLowPowerModeEnabled: false,
            isBatteryPowered: false,
            isCharging: false,
            heavyProcessDetected: false,
            configuredForegroundInterval: nil
        )
        XCTAssertEqual(bgControlled, 4.0)

        // 5. Background Low Power Mode
        let bgLowPower = PollingPolicy.dynamicInterval(
            isScreenAsleep: false,
            isUnderSystemThermalPressure: false,
            isDashboardVisible: false,
            isMenuBarVisible: false,
            hasControlledFans: false,
            isLowPowerModeEnabled: true,
            isBatteryPowered: true,
            isCharging: false,
            heavyProcessDetected: false,
            configuredForegroundInterval: nil
        )
        XCTAssertEqual(bgLowPower, 10.0)

        // 6. Background On Battery
        let bgBattery = PollingPolicy.dynamicInterval(
            isScreenAsleep: false,
            isUnderSystemThermalPressure: false,
            isDashboardVisible: false,
            isMenuBarVisible: false,
            hasControlledFans: false,
            isLowPowerModeEnabled: false,
            isBatteryPowered: true,
            isCharging: false,
            heavyProcessDetected: false,
            configuredForegroundInterval: nil
        )
        XCTAssertEqual(bgBattery, 8.0)

        // 7. Background Heavy Process
        let bgHeavy = PollingPolicy.dynamicInterval(
            isScreenAsleep: false,
            isUnderSystemThermalPressure: false,
            isDashboardVisible: false,
            isMenuBarVisible: false,
            hasControlledFans: false,
            isLowPowerModeEnabled: false,
            isBatteryPowered: false,
            isCharging: true,
            heavyProcessDetected: true,
            configuredForegroundInterval: nil
        )
        XCTAssertEqual(bgHeavy, 8.0)

        // 8. Background default monitoring on AC
        let bgDefault = PollingPolicy.dynamicInterval(
            isScreenAsleep: false,
            isUnderSystemThermalPressure: false,
            isDashboardVisible: false,
            isMenuBarVisible: false,
            hasControlledFans: false,
            isLowPowerModeEnabled: false,
            isBatteryPowered: false,
            isCharging: true,
            heavyProcessDetected: false,
            configuredForegroundInterval: nil
        )
        XCTAssertEqual(bgDefault, 6.0)
    }

    func testPersistentHistorySamplingIncreasesResolutionWhenNeeded() {
        XCTAssertEqual(
            PersistentHistorySamplingPolicy.interval(
                hasControlledFans: false,
                isUnderSystemThermalPressure: false,
                secondsSincePowerTransition: 10,
                compositeTemperature: 50,
                maximumTemperature: 60
            ),
            8
        )
        XCTAssertEqual(
            PersistentHistorySamplingPolicy.interval(
                hasControlledFans: true,
                isUnderSystemThermalPressure: false,
                secondsSincePowerTransition: 180,
                compositeTemperature: 50,
                maximumTemperature: 60
            ),
            12
        )
        XCTAssertEqual(
            PersistentHistorySamplingPolicy.interval(
                hasControlledFans: false,
                isUnderSystemThermalPressure: false,
                secondsSincePowerTransition: 180,
                compositeTemperature: 76,
                maximumTemperature: 80
            ),
            10
        )
        XCTAssertEqual(
            PersistentHistorySamplingPolicy.interval(
                hasControlledFans: false,
                isUnderSystemThermalPressure: false,
                secondsSincePowerTransition: .infinity,
                compositeTemperature: 50,
                maximumTemperature: 60
            ),
            60
        )
    }

    func testFanAutomationActionRepresentations() {
        let allActions: [FanAutomationAction] = [.automatic, .intelligent, .silent, .balanced, .maximum]
        for action in allActions {
            XCTAssertFalse(action.rawValue.isEmpty)
            XCTAssertFalse(action.localizedName.isEmpty)
        }
        XCTAssertEqual(FanAutomationAction.automatic.localizedName, "Automático")
        XCTAssertEqual(FanAutomationAction.intelligent.localizedName, "Inteligente")
        XCTAssertEqual(FanAutomationAction.silent.localizedName, "Silencioso")
        XCTAssertEqual(FanAutomationAction.balanced.localizedName, "Equilibrado")
        XCTAssertEqual(FanAutomationAction.maximum.localizedName, "Máximo")
    }

    @MainActor
    func testCoolingProfileStoreSearchAndDefaults() {
        let store = CoolingProfileStore()
        XCTAssertFalse(store.profiles.isEmpty)
        XCTAssertNotNil(store.selectedProfile)

        let rules = [
            SensorFanRule(
                name: "Regla Test",
                source: .composite,
                sourceID: nil,
                isEnabled: true,
                curve: [
                    ThermalCurvePoint(temperature: 45, fanFraction: 0.2),
                    ThermalCurvePoint(temperature: 80, fanFraction: 1.0)
                ]
            )
        ]
        let customProfile = FanControlProfile(
            name: "Perfil Prueba Rendimiento",
            rules: rules,
            minimumFraction: 0.1,
            maximumFraction: 0.9,
            isBuiltIn: false,
            fixedSpeedRPM: nil
        )
        let found = store.profiles.first {
            $0.name.localizedCaseInsensitiveCompare("equilibrado") == .orderedSame
        }
        XCTAssertNotNil(found)
        XCTAssertFalse(customProfile.rules.isEmpty)
        XCTAssertEqual(customProfile.rules.first?.curve.count, 2)
    }

    func testSensorRuleSourceCalculations() {
        let sensors = [
            TemperatureSensor(id: "cpu-1", name: "CPU 1", category: .cpu, temperature: 65, icon: "cpu"),
            TemperatureSensor(id: "gpu-1", name: "GPU 1", category: .gpu, temperature: 55, icon: "personalhotspot"),
            TemperatureSensor(id: "bat-1", name: "Batería", category: .battery, temperature: 33, icon: "battery.100")
        ]

        let compositeRule = SensorFanRule(
            name: "Composite",
            source: .composite,
            sourceID: nil,
            isEnabled: true,
            curve: []
        )
        XCTAssertEqual(compositeRule.observedTemperature(sensors: sensors, compositeTemperature: 62.5), 62.5)

        let hottestRule = SensorFanRule(
            name: "Hottest",
            source: .hottest,
            sourceID: nil,
            isEnabled: true,
            curve: []
        )
        XCTAssertEqual(hottestRule.observedTemperature(sensors: sensors, compositeTemperature: 62.5), 65.0)

        let gpuCategoryRule = SensorFanRule(
            name: "GPU Category",
            source: .category,
            sourceID: SensorCategory.gpu.rawValue,
            isEnabled: true,
            curve: []
        )
        XCTAssertEqual(gpuCategoryRule.observedTemperature(sensors: sensors, compositeTemperature: 62.5), 55.0)
    }

    @MainActor
    func testProcessMonitorStateAndNoiseFiltering() {
        let processMonitor = ProcessMonitorService(automaticallyStarts: false)
        XCTAssertFalse(processMonitor.isSuspended)
        processMonitor.isSuspended = true
        XCTAssertTrue(processMonitor.isSuspended)
        processMonitor.isPresentationActive = true
        XCTAssertTrue(processMonitor.isPresentationActive)
        processMonitor.isBatteryPowered = true
        XCTAssertTrue(processMonitor.isBatteryPowered)

        // Noise filtering
        XCTAssertFalse(TelemetryPublicationPolicy.shouldPublishTemperature(previous: 45.0, next: 45.05))
        XCTAssertTrue(TelemetryPublicationPolicy.shouldPublishTemperature(previous: 45.0, next: 45.3))
        XCTAssertFalse(TelemetryPublicationPolicy.shouldPublishFanRPM(previous: 2000, next: 2005))
        XCTAssertTrue(TelemetryPublicationPolicy.shouldPublishFanRPM(previous: 2000, next: 2025))
    }

    // MARK: - Gamer Mode Tests

    func testFanModeGamerExistsAndRoundTrips() throws {
        let gamer = FanMode.gamer
        XCTAssertEqual(gamer.rawValue, "gamer")

        let encoded = try JSONEncoder().encode(gamer)
        let decoded = try JSONDecoder().decode(FanMode.self, from: encoded)
        XCTAssertEqual(decoded, .gamer)
    }

    func testFanModeGamerStatusText() {
        let fan = Fan(
            id: 0,
            name: "Test",
            actualRPM: 5200,
            minimumRPM: 2000,
            maximumRPM: 6800,
            targetRPM: 5200,
            mode: .gamer
        )
        XCTAssertEqual(fan.mode, .gamer)
        // Gamer mode should have a status text that contains "Gamer"
        let status = fan.statusText
        XCTAssertTrue(status.lowercased().contains("gamer"), "Expected statusText to contain 'gamer', got: \(status)")
    }

    func testGamingProcessDetection() {
        // CrossOver must be detected as gaming/emulator
        XCTAssertTrue(ProcessTreeInspectionPolicy.isGamingOrEmulator(
            bundleID: "com.codeweavers.CrossOver",
            localizedName: "CrossOver"
        ))
        // Whisky must be detected as gaming/emulator
        XCTAssertTrue(ProcessTreeInspectionPolicy.isGamingOrEmulator(
            bundleID: "com.isaacmarovitz.Whisky",
            localizedName: "Whisky"
        ))
        // Steam must be detected
        XCTAssertTrue(ProcessTreeInspectionPolicy.isGamingOrEmulator(
            bundleID: "com.valvesoftware.steam",
            localizedName: "Steam"
        ))
        // Regular apps must not be detected as gaming
        XCTAssertFalse(ProcessTreeInspectionPolicy.isGamingOrEmulator(
            bundleID: "com.apple.Safari",
            localizedName: "Safari"
        ))
        XCTAssertFalse(ProcessTreeInspectionPolicy.isGamingOrEmulator(
            bundleID: "com.apple.finder",
            localizedName: "Finder"
        ))
    }

    func testShaderCompilerDetection() {
        // MTLCompilerService is the main shader compiler (matches "mtlcompiler")
        XCTAssertTrue(ProcessTreeInspectionPolicy.isShaderCompilerOrRenderWorker(
            bundleID: nil,
            localizedName: "MTLCompilerService"
        ))
        // Metal shader processes (matches "metal")
        XCTAssertTrue(ProcessTreeInspectionPolicy.isShaderCompilerOrRenderWorker(
            bundleID: nil,
            localizedName: "com.apple.MetalShaderCache"
        ))
        // Wine device workers (matches "winedevice")
        XCTAssertTrue(ProcessTreeInspectionPolicy.isShaderCompilerOrRenderWorker(
            bundleID: nil,
            localizedName: "winedevice.exe"
        ))
        // Normal processes must not be flagged
        XCTAssertFalse(ProcessTreeInspectionPolicy.isShaderCompilerOrRenderWorker(
            bundleID: "com.apple.Safari",
            localizedName: "Safari"
        ))
        XCTAssertFalse(ProcessTreeInspectionPolicy.isShaderCompilerOrRenderWorker(
            bundleID: "com.apple.finder",
            localizedName: "Finder"
        ))
    }

    func testThermalPredictionGamingFlag() {
        // A prediction with a gaming bundleID should trigger shouldActNow
        // even with very low confidence and observation count
        let prediction = ThermalPrediction(
            bundleID: "com.codeweavers.CrossOver",
            appName: "CrossOver",
            recommendedPreRampRPM: 5200,
            expectedPeakTemp: 95,
            expectedTimeToHeat: 30,
            confidence: 0.15,
            isComboEffect: false,
            comboPartnerName: nil,
            observationCount: 1,
            modelConfidence: 0.15,
            explanation: "Test gaming prediction"
        )
        XCTAssertTrue(prediction.isGamingOrTranslation,
            "CrossOver should be detected as gaming/translation layer")
        XCTAssertTrue(prediction.shouldActNow,
            "Gaming predictions should activate pre-ramp at confidence >= 0.15 with observationCount >= 1")

        // Non-gaming prediction with same confidence should NOT act
        let regularPrediction = ThermalPrediction(
            bundleID: "com.apple.Xcode",
            appName: "Xcode",
            recommendedPreRampRPM: 3500,
            expectedPeakTemp: 95,
            expectedTimeToHeat: 30,
            confidence: 0.15,
            isComboEffect: false,
            comboPartnerName: nil,
            observationCount: 1,
            modelConfidence: 0.15,
            explanation: "Test regular prediction"
        )
        XCTAssertFalse(regularPrediction.isGamingOrTranslation,
            "Xcode should not be detected as gaming")
        XCTAssertFalse(regularPrediction.shouldActNow,
            "Non-gaming predictions need higher confidence to act")
    }

    func testMenuBarModeChoiceGamerRoundTrip() {
        // Verify FanMode.gamer maps through all 4 modes in MenuBarPresentationPolicy
        let allGamer = [
            Fan(id: 0, name: "Left", actualRPM: 5000, minimumRPM: 2000,
                maximumRPM: 6800, targetRPM: 5000, mode: .gamer),
            Fan(id: 1, name: "Right", actualRPM: 5000, minimumRPM: 2000,
                maximumRPM: 6800, targetRPM: 5000, mode: .gamer)
        ]
        XCTAssertEqual(
            MenuBarPresentationPolicy.unifiedMode(in: allGamer),
            .gamer,
            "Two fans in .gamer mode should yield unifiedMode == .gamer"
        )

        // Mixed gamer + auto should yield nil (mixed)
        var mixed = allGamer
        mixed[1].mode = .auto
        XCTAssertNil(MenuBarPresentationPolicy.unifiedMode(in: mixed),
            "Gamer + Auto should be considered mixed mode")
    }

    func test007AndTranslationKeywordsDetection() {
        // 1. Check 007 and Shader Commander predictions
        let game007Prediction = ThermalPrediction(
            bundleID: "com.codeweavers.CrossOverHelper.007FirstLight",
            appName: "007FirstLight",
            recommendedPreRampRPM: 6200,
            expectedPeakTemp: 98,
            expectedTimeToHeat: 25,
            confidence: 0.20,
            isComboEffect: false,
            comboPartnerName: nil,
            observationCount: 1,
            modelConfidence: 0.20,
            explanation: "007 game test"
        )
        XCTAssertTrue(game007Prediction.isGamingOrTranslation,
            "007FirstLight should be detected as gaming/translation layer")
        XCTAssertTrue(game007Prediction.shouldActNow,
            "007FirstLight prediction should trigger immediate pre-ramp")

        // 2. Check is3DTranslationLayer helper method
        XCTAssertTrue(AdaptiveLearningEngine.is3DTranslationLayer(
            bundleID: "com.codeweavers.CrossOverHelper.8EB4882478C303886EF77ABB9726CED7.F5FA92083E5EC7A2C909D2E91C5B0989",
            displayName: "007FirstLight"
        ))
        XCTAssertTrue(AdaptiveLearningEngine.is3DTranslationLayer(
            bundleID: "com.apple.metal.shadercommander",
            displayName: "007 Shader Commander"
        ))
        XCTAssertTrue(AdaptiveLearningEngine.is3DTranslationLayer(
            bundleID: "com.whisky.app",
            displayName: "Whisky"
        ))
        XCTAssertTrue(AdaptiveLearningEngine.is3DTranslationLayer(
            bundleID: "com.d3dmetal.runtime",
            displayName: "D3DMetal"
        ))
    }

    func testThermalNeuralNetworkForwardAndBackprop() {
        var network = ThermalNeuralNetwork()

        // 1. Feature extraction
        let features = ThermalNeuralNetwork.extractFeatures(
            startTemp: 55.0,
            cpuTemp: 75.0,
            gpuTemp: 70.0,
            cpuUsage: 0.80,
            durationSeconds: 300.0,
            hourOfDay: 14,
            isOnBattery: false,
            workloadFraction: 0.70
        )
        XCTAssertEqual(features.count, 10)
        XCTAssertTrue(features.allSatisfy { $0.isFinite })

        // 2. Initial prediction is bounded
        let initialPred = network.predict(features: features)
        XCTAssertGreaterThanOrEqual(initialPred, 30.0)
        XCTAssertLessThanOrEqual(initialPred, 115.0)

        // 3. Online training convergence test
        let targetTemp = 92.5
        for _ in 0..<20 {
            network.train(features: features, targetTempCelsius: targetTemp)
        }

        let trainedPred = network.predict(features: features)
        XCTAssertTrue(trainedPred.isFinite)
        XCTAssertGreaterThan(network.trainingSampleCount, 0)
        XCTAssertLessThan(abs(trainedPred - targetTemp), 30.0, "Trained neural network should move closer to target")
    }

    func testAutonomousWorkloadClassifier() {
        // 1. Gaming / 3D Emulation
        let gamingClassification = AutonomousWorkloadClassifier.classify(
            activeBundleIDs: ["com.codeweavers.CrossOverHelper.007FirstLight"],
            appNames: ["com.codeweavers.CrossOverHelper.007FirstLight": "007FirstLight"],
            totalGameOrHeavyCPU: 320.0,
            maxProcessRSSMB: 850.0,
            gpuTemperature: 84.0,
            cpuTemperature: 92.0,
            thermalSlope: 0.15
        )
        XCTAssertEqual(gamingClassification.category, .gaming3D)
        XCTAssertGreaterThanOrEqual(gamingClassification.confidence, 0.85)

        // 2. Heavy CPU Compilation
        let compileClassification = AutonomousWorkloadClassifier.classify(
            activeBundleIDs: ["com.apple.dt.Xcode"],
            appNames: ["com.apple.dt.Xcode": "Xcode"],
            totalGameOrHeavyCPU: 450.0,
            maxProcessRSSMB: 300.0,
            gpuTemperature: 45.0,
            cpuTemperature: 90.0,
            thermalSlope: 0.20
        )
        XCTAssertEqual(compileClassification.category, .heavyCompute)

        // 3. Local AI / Large Memory Footprint
        let aiClassification = AutonomousWorkloadClassifier.classify(
            activeBundleIDs: ["ai.mlx.runner"],
            appNames: ["ai.mlx.runner": "MLX Ingest"],
            totalGameOrHeavyCPU: 120.0,
            maxProcessRSSMB: 4200.0,
            gpuTemperature: 65.0,
            cpuTemperature: 72.0,
            thermalSlope: 0.04
        )
        XCTAssertEqual(aiClassification.category, .localAI)

        // 4. Idle
        let idleClassification = AutonomousWorkloadClassifier.classify(
            activeBundleIDs: ["com.apple.finder"],
            appNames: ["com.apple.finder": "Finder"],
            totalGameOrHeavyCPU: 2.0,
            maxProcessRSSMB: 80.0,
            gpuTemperature: 38.0,
            cpuTemperature: 42.0,
            thermalSlope: 0.0
        )
        XCTAssertEqual(idleClassification.category, .idle)
    }

    func testWorkloadHysteresisFilter() {
        var filter = WorkloadHysteresisFilter(maxHoldCycles: 4)

        // 1. Initial High Demand (Gaming 3D)
        let gaming = AutonomousWorkloadClassification(
            category: .gaming3D,
            confidence: 0.95,
            primaryProcessName: "007FirstLight",
            reason: "3D Game active",
            isHeuristicallyBoosted: true
        )
        let out1 = filter.update(raw: gaming)
        XCTAssertEqual(out1.category, .gaming3D)

        // 2. CPU dips momentarily into Idle (e.g. pause menu or load screen)
        let idle = AutonomousWorkloadClassification(
            category: .idle,
            confidence: 0.90,
            primaryProcessName: "Finder",
            reason: "Idle",
            isHeuristicallyBoosted: false
        )
        // Filter must HOLD gaming3D for 4 cycles
        let out2 = filter.update(raw: idle)
        XCTAssertEqual(out2.category, .gaming3D, "Filter should hold high-priority workload during temporary CPU dip")
        XCTAssertTrue(out2.reason.contains("Retención por histéresis"))

        let out3 = filter.update(raw: idle)
        XCTAssertEqual(out3.category, .gaming3D)

        let out4 = filter.update(raw: idle)
        XCTAssertEqual(out4.category, .gaming3D)

        let out5 = filter.update(raw: idle)
        XCTAssertEqual(out5.category, .gaming3D)

        // 5th cycle of sustained idle -> should now transition to idle cleanly
        let out6 = filter.update(raw: idle)
        XCTAssertEqual(out6.category, .idle, "Filter should transition to idle after hold window expires")
    }

    func testThermalNeuralNetworkRobustnessAndClipping() {
        var network = ThermalNeuralNetwork()

        // 1. Robustness against NaN and extreme values in features
        let badFeatures = [Double.nan, Double.infinity, -100.0, 500.0, Double.nan, 0.0, 0.0, 0.0, 0.0, 0.0]
        let safeExtracted = ThermalNeuralNetwork.extractFeatures(
            startTemp: Double.nan,
            cpuTemp: Double.infinity,
            gpuTemp: -50.0,
            cpuUsage: Double.nan,
            durationSeconds: -10.0,
            hourOfDay: 25,
            isOnBattery: false,
            workloadFraction: Double.infinity
        )
        XCTAssertEqual(safeExtracted.count, 10)
        XCTAssertTrue(safeExtracted.allSatisfy { $0.isFinite })

        // 2. Predict is guarded against non-finite feature vectors
        let fallbackPred = network.predict(features: badFeatures)
        XCTAssertTrue(fallbackPred.isFinite)
        XCTAssertGreaterThanOrEqual(fallbackPred, 30.0)

        // 3. Heavy training with extreme target does not explode or produce NaN
        for _ in 0..<50 {
            network.train(features: safeExtracted, targetTempCelsius: 120.0)
        }
        XCTAssertTrue(network.isHealthy)
        XCTAssertTrue(network.layer1.isFinite)
        XCTAssertTrue(network.layer2.isFinite)
        XCTAssertTrue(network.layer3.isFinite)

        let predAfterExtreme = network.predict(features: safeExtracted)
        XCTAssertTrue(predAfterExtreme.isFinite)
        XCTAssertGreaterThanOrEqual(predAfterExtreme, 30.0)
        XCTAssertLessThanOrEqual(predAfterExtreme, 115.0)
    }

    @MainActor
    func testLearningPersistenceSurvivesRestartAndRecoversBackup() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("VentiladorLearning-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "VentiladorLearningTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            try? fileManager.removeItem(at: directory)
            preferences.removePersistentDomain(forName: suiteName)
        }

        let first = AdaptiveLearningEngine(storageDirectory: directory, preferences: preferences)
        var profile = AppThermalProfile(id: "com.example.heavy", displayName: "Heavy Test")
        profile.observationCount = 4
        profile.confidence = 0.4
        profile.avgPeakTemp = 76
        profile.lastSeen = Date()
        first.sortedProfiles = [profile]
        first.pidTracker.totalCycles = 111
        first.recordAppliedControl(
            appName: profile.displayName,
            profileName: "Equilibrado",
            targetRPM: 3_600,
            temperature: 72,
            confidence: 0.6
        )
        first.flushPendingSave()

        let primaryURL = directory.appendingPathComponent("learning_profiles.json")
        let backupURL = primaryURL.appendingPathExtension("backup")
        XCTAssertTrue(fileManager.fileExists(atPath: primaryURL.path))
        XCTAssertTrue(fileManager.fileExists(atPath: backupURL.path))

        let restarted = AdaptiveLearningEngine(storageDirectory: directory, preferences: preferences)
        XCTAssertEqual(restarted.sortedProfiles.first?.id, profile.id)
        XCTAssertEqual(restarted.sortedProfiles.first?.observationCount, 4)
        XCTAssertEqual(restarted.pidTracker.totalCycles, 111)
        XCTAssertFalse(restarted.recoveredFromBackup)

        restarted.sortedProfiles[0].observationCount = 5
        restarted.sortedProfiles[0].confidence = 0.5
        restarted.recordAppliedControl(
            appName: profile.displayName,
            profileName: "Equilibrado",
            targetRPM: 4_100,
            temperature: 78,
            confidence: 0.7
        )
        restarted.flushPendingSave()

        try Data("not-json".utf8).write(to: primaryURL, options: .atomic)
        let recovered = AdaptiveLearningEngine(storageDirectory: directory, preferences: preferences)
        XCTAssertTrue(recovered.recoveredFromBackup)
        XCTAssertEqual(recovered.sortedProfiles.first?.observationCount, 4)
        XCTAssertTrue(recovered.recentEvents.contains { $0.kind == .recovery })
        XCTAssertTrue(fileManager.fileExists(atPath: primaryURL.path))
        XCTAssertTrue(
            try fileManager.contentsOfDirectory(atPath: directory.path)
                .contains { $0.hasPrefix("learning_profiles.corrupt-") }
        )
    }

    func testSensorAndProcessPollingPoliciesReduceBackgroundWork() {
        XCTAssertTrue(SensorPollingPolicy.shouldReadAllSensors(
            isDashboardVisible: true,
            isMenuBarVisible: false,
            isUnderSystemThermalPressure: false,
            hasControlledFans: true,
            secondsSinceFullRefresh: 1
        ))
        XCTAssertFalse(SensorPollingPolicy.shouldReadAllSensors(
            isDashboardVisible: false,
            isMenuBarVisible: false,
            isUnderSystemThermalPressure: false,
            hasControlledFans: true,
            secondsSinceFullRefresh: 8
        ))
        XCTAssertTrue(SensorPollingPolicy.shouldReadAllSensors(
            isDashboardVisible: false,
            isMenuBarVisible: false,
            isUnderSystemThermalPressure: false,
            hasControlledFans: true,
            secondsSinceFullRefresh: 12
        ))
        XCTAssertEqual(SensorPollingPolicy.backgroundBudget(hasControlledFans: true), 10)
        XCTAssertEqual(SensorPollingPolicy.backgroundBudget(hasControlledFans: false), 6)
        XCTAssertEqual(ProcessMonitoringPolicy.interval(isPresentationActive: true, isBatteryPowered: false), 8)
        XCTAssertEqual(ProcessMonitoringPolicy.interval(isPresentationActive: false, isBatteryPowered: false), 20)
        XCTAssertEqual(ProcessMonitoringPolicy.interval(isPresentationActive: false, isBatteryPowered: true), 45)
    }

    func testRPMHistoryDownsamplingPreservesControlSpike() {
        let now = Date()
        let points = (0..<800).map { index in
            FanRPMDataPoint(
                timestamp: now.addingTimeInterval(Double(index)),
                seriesID: "rpm.target",
                rpm: index == 411 ? 6_500 : 2_400 + sin(Double(index)) * 80
            )
        }
        let reduced = FanRPMHistoryDownsampler.preservingExtrema(points, maximumPointsPerSeries: 100)
        XCTAssertLessThanOrEqual(reduced.count, 100)
        XCTAssertEqual(reduced.map(\.rpm).max(), 6_500)
    }

    func testBuiltInGamerProfileExistsAndValid() {
        let gamerProfile = FanControlProfile.builtIns.first(where: { $0.name == "Gamer" })
        XCTAssertNotNil(gamerProfile, "Gamer profile must be present in built-in profiles")
        XCTAssertEqual(gamerProfile?.minimumFraction, 0.20, "Gamer profile must guarantee minimum 20% RPM pre-ramp")
        XCTAssertEqual(gamerProfile?.rules.first?.source, .hottest, "Gamer profile must track hottest sensor")

        // Verify target fraction on high temp
        let sensor = TemperatureSensor(id: "TPCD", name: "CPU Die", category: .cpu, temperature: 82.0, icon: "cpu")
        let highTempFraction = gamerProfile?.targetFraction(sensors: [sensor], compositeTemperature: 82.0)
        XCTAssertEqual(highTempFraction, 1.0, "Gamer profile must reach 100% fan at 82°C")
    }
}
