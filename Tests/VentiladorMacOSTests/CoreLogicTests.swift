import XCTest
import CryptoKit
import ServiceManagement
@testable import VentiladorMacOS
@testable import VentiladorSMCCore
@testable import VentiladorXPCProtocol
@testable import VentiladorUpdateCore

final class CoreLogicTests: XCTestCase {
    func testAppMetadataHasSafeNonEmptyFallbacks() {
        XCTAssertFalse(AppMetadata.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertFalse(AppMetadata.build.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func testShortcutProfileResolutionRejectsEmptyAndPrefersExactMatches() {
        let profiles = [
            FanControlProfile(name: "Inteligente"),
            FanControlProfile(name: "Inteligente Gamer"),
            FanControlProfile(name: "Silencioso")
        ]

        XCTAssertNil(FanAutomationBridge.profile(named: "   ", in: profiles))
        XCTAssertEqual(
            FanAutomationBridge.profile(named: " inteligente ", in: profiles)?.name,
            "Inteligente"
        )
        XCTAssertEqual(
            FanAutomationBridge.profile(named: "gamer", in: profiles)?.name,
            "Inteligente Gamer"
        )
    }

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
                icon: "square.stack.3d.up.fill"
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

    func testPhysicalMapFitsActualCompactCanvasWithoutOverlaps() {
        // These are canvas sizes after the dashboard's and map's padding,
        // including the actual 578 × 358 pt minimum rather than the 650 pt deck.
        for width in [578.0, 600.0, 650.0, 800.0, 900.0, 1_280.0, 1_600.0] {
            for height in [358.0, 390.0, 480.0, 720.0, 1_000.0] {
                for hasAmbient in [false, true] {
                    let size = CGSize(width: width, height: height)
                    let layout = MotherboardMapLayout(size: size, hasAmbient: hasAmbient)
                    var rectangles = [
                        layout.leftFan, layout.rightFan, layout.memory, layout.ssd,
                        layout.cpu, layout.gpu, layout.battery
                    ]
                    if let ambient = layout.ambient { rectangles.append(ambient) }
                    let context = "canvas \(size), ambient \(hasAmbient)"

                    for rect in rectangles {
                        XCTAssertGreaterThanOrEqual(rect.minX, 0, context)
                        XCTAssertGreaterThanOrEqual(rect.minY, 0, context)
                        XCTAssertLessThanOrEqual(rect.maxX, width, context)
                        XCTAssertLessThanOrEqual(rect.maxY, height, context)
                    }
                    for (index, rect) in rectangles.enumerated() {
                        for other in rectangles.dropFirst(index + 1) {
                            XCTAssertFalse(rect.intersects(other), context)
                            let horizontalGap = max(rect.minX - other.maxX, other.minX - rect.maxX)
                            let verticalGap = max(rect.minY - other.maxY, other.minY - rect.maxY)
                            XCTAssertGreaterThanOrEqual(
                                max(horizontalGap, verticalGap),
                                MotherboardMapLayout.minimumSeparation - 0.000_001,
                                "\(context): \(rect) versus \(other)"
                            )
                        }
                    }
                }
            }
        }
    }

    func testPhysicalMapKeepsPairedNodesAndMarginsMirrored() {
        for size in [CGSize(width: 578, height: 358), CGSize(width: 900, height: 650), CGSize(width: 1_600, height: 1_000)] {
            for hasAmbient in [false, true] {
                let layout = MotherboardMapLayout(size: size, hasAmbient: hasAmbient)
                for (left, right) in [(layout.leftFan, layout.rightFan), (layout.memory, layout.ssd), (layout.cpu, layout.gpu)] {
                    XCTAssertEqual(left.midX + right.midX, size.width, accuracy: 0.000_001)
                    XCTAssertEqual(left.midY, right.midY, accuracy: 0.000_001)
                    XCTAssertEqual(left.size, right.size)
                }
                XCTAssertEqual(layout.leftFan.minX, size.width - layout.rightFan.maxX, accuracy: 0.000_001)
                XCTAssertEqual(layout.memory.minY, size.height - layout.battery.maxY, accuracy: 0.000_001)
                if let ambient = layout.ambient {
                    XCTAssertEqual(layout.battery.midX + ambient.midX, size.width, accuracy: 0.000_001)
                    XCTAssertEqual(layout.battery.size, ambient.size)
                    XCTAssertGreaterThanOrEqual(ambient.minX - layout.battery.maxX, 24 - 0.000_001)
                } else {
                    XCTAssertEqual(layout.battery.midX, size.width / 2, accuracy: 0.000_001)
                }
            }
        }
    }

    func testDashboardAnimationsStopWhenNotActivelyPresented() {
        XCTAssertFalse(DashboardAnimationPolicy.allowsLiveAnimation(
            isDashboardActive: false,
            reduceMotionEnabled: false
        ))
        XCTAssertFalse(DashboardAnimationPolicy.shouldPulseLearningIndicator(
            isDashboardActive: false,
            isObserving: true,
            reduceMotionEnabled: false
        ))
        XCTAssertTrue(DashboardAnimationPolicy.shouldPulseLearningIndicator(
            isDashboardActive: true,
            isObserving: true,
            reduceMotionEnabled: false
        ))
    }

    func testDashboardAnimationsRespectReduceMotion() {
        XCTAssertFalse(DashboardAnimationPolicy.allowsLiveAnimation(
            isDashboardActive: true,
            reduceMotionEnabled: true
        ))
        XCTAssertFalse(DashboardAnimationPolicy.shouldPulseLearningIndicator(
            isDashboardActive: true,
            isObserving: true,
            reduceMotionEnabled: true
        ))
        XCTAssertFalse(DashboardAnimationPolicy.shouldPulseLearningIndicator(
            isDashboardActive: true,
            isObserving: false,
            reduceMotionEnabled: false
        ))
    }

    func testEveryControlledModeUsesTheRequiredSafetyPaths() {
        XCTAssertFalse(FanControlModePolicy.requiresActiveControl(.auto))
        XCTAssertTrue(FanControlModePolicy.requiresActiveControl(.manual))
        XCTAssertTrue(FanControlModePolicy.requiresActiveControl(.smart))
        XCTAssertTrue(FanControlModePolicy.requiresActiveControl(.gamer))

        XCTAssertFalse(FanControlModePolicy.usesAdaptiveTarget(.auto))
        XCTAssertFalse(FanControlModePolicy.usesAdaptiveTarget(.manual))
        XCTAssertTrue(FanControlModePolicy.usesAdaptiveTarget(.smart))
        XCTAssertTrue(FanControlModePolicy.usesAdaptiveTarget(.gamer))
    }

    func testThermalTelemetryFailSafeIgnoresFanOnlySuccess() {
        XCTAssertEqual(
            ThermalTelemetryFreshnessPolicy.validTemperatureReadCount([
                61, nil, .nan, 130, 74
            ]),
            2
        )
        XCTAssertFalse(ThermalTelemetryFreshnessPolicy.shouldEnterFailSafe(
            hasControlledFans: false,
            attemptedTemperatureReads: 8,
            successfulTemperatureReads: 0,
            consecutiveFailures: 9,
            secondsSinceLastSuccess: 90
        ))
        XCTAssertFalse(ThermalTelemetryFreshnessPolicy.shouldEnterFailSafe(
            hasControlledFans: true,
            attemptedTemperatureReads: 8,
            successfulTemperatureReads: 1,
            consecutiveFailures: 9,
            secondsSinceLastSuccess: 90
        ))
        XCTAssertTrue(ThermalTelemetryFreshnessPolicy.shouldEnterFailSafe(
            hasControlledFans: true,
            attemptedTemperatureReads: 8,
            successfulTemperatureReads: 0,
            consecutiveFailures: 3,
            secondsSinceLastSuccess: 12
        ))
        XCTAssertTrue(ThermalTelemetryFreshnessPolicy.shouldEnterFailSafe(
            hasControlledFans: true,
            attemptedTemperatureReads: 8,
            successfulTemperatureReads: 0,
            consecutiveFailures: 1,
            secondsSinceLastSuccess: 16
        ))
        XCTAssertTrue(ThermalTelemetryFreshnessPolicy.isStale(
            attemptedTemperatureReads: 8,
            successfulTemperatureReads: 0,
            consecutiveFailures: 3,
            secondsSinceLastSuccess: 12
        ))
        XCTAssertFalse(ThermalTelemetryFreshnessPolicy.isStale(
            attemptedTemperatureReads: 8,
            successfulTemperatureReads: 1,
            consecutiveFailures: 9,
            secondsSinceLastSuccess: 90
        ))
    }

    func testThermalStatusNeverClaimsStabilityForMissingOrStaleData() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(
            ThermalStatusPolicy.summary(snapshot: nil, now: now)
                .contains("No hay telemetría")
        )

        let stale = ThermalStatusSnapshot(
            timestamp: now.addingTimeInterval(-61),
            compositeTemperature: 48,
            maximumTemperature: 52,
            actualFanRPMs: [2_400],
            mode: .auto,
            profileName: "Equilibrado"
        )
        let staleSummary = ThermalStatusPolicy.summary(snapshot: stale, now: now)
        XCTAssertTrue(staleSummary.contains("No hay datos térmicos recientes"))
        XCTAssertTrue(staleSummary.contains("no puede confirmar"))

        let elevated = ThermalStatusSnapshot(
            timestamp: now,
            compositeTemperature: 72,
            maximumTemperature: 82,
            actualFanRPMs: [3_000, 3_400],
            mode: .gamer,
            profileName: "Gamer"
        )
        let elevatedSummary = ThermalStatusPolicy.summary(snapshot: elevated, now: now)
        XCTAssertTrue(elevatedSummary.contains("82.0 °C"))
        XCTAssertTrue(elevatedSummary.contains("elevado"))
        XCTAssertTrue(elevatedSummary.contains("3200 RPM"))
        XCTAssertTrue(elevatedSummary.contains("Modo Gamer"))
    }

    func testThermalStatusPublicationIsThrottledButModeChangesAreImmediate() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let previous = ThermalStatusSnapshot(
            timestamp: now.addingTimeInterval(-10),
            compositeTemperature: 50,
            maximumTemperature: 55,
            actualFanRPMs: [2_400],
            mode: .auto,
            profileName: "Equilibrado"
        )
        let unchanged = ThermalStatusSnapshot(
            timestamp: now,
            compositeTemperature: 50.2,
            maximumTemperature: 55.2,
            actualFanRPMs: [2_450],
            mode: .auto,
            profileName: "Equilibrado"
        )
        XCTAssertFalse(ThermalStatusPolicy.shouldPublish(
            previous: previous,
            next: unchanged,
            now: now
        ))

        let changedMode = ThermalStatusSnapshot(
            timestamp: now,
            compositeTemperature: 50.2,
            maximumTemperature: 55.2,
            actualFanRPMs: [2_450],
            mode: .gamer,
            profileName: "Gamer"
        )
        XCTAssertTrue(ThermalStatusPolicy.shouldPublish(
            previous: previous,
            next: changedMode,
            now: now
        ))
        XCTAssertTrue(ThermalStatusPolicy.shouldPublish(
            previous: nil,
            next: unchanged,
            now: now
        ))
    }

    func testShortcutBridgeKeepsOnlyTheLatestRequestedControl() throws {
        let suiteName = "VentiladorMacOSTests.shortcuts.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        FanAutomationBridge.enqueue(action: .maximum, defaults: defaults)
        XCTAssertEqual(
            defaults.string(forKey: FanAutomationBridge.pendingActionKey),
            FanAutomationAction.maximum.rawValue
        )

        let profileID = UUID()
        FanAutomationBridge.enqueue(profileID: profileID, defaults: defaults)
        XCTAssertNil(defaults.string(forKey: FanAutomationBridge.pendingActionKey))
        XCTAssertEqual(
            defaults.string(forKey: FanAutomationBridge.pendingProfileIDKey),
            profileID.uuidString
        )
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

    func testTrajectoryAnticipatesCredibleHeatingWithoutReactingToNoise() {
        let rapidRise = ThermalTrajectoryPolicy.assess(
            currentTemperature: 66,
            predictedTemperature30s: 70,
            slopePerMinute: 4,
            confidence: 0.92
        )
        XCTAssertTrue(rapidRise.isActivelyAnticipating)
        XCTAssertGreaterThan(rapidRise.anticipatoryFloorFraction, 0.35)
        XCTAssertLessThanOrEqual(rapidRise.anticipatoryFloorFraction, 0.80)

        let weakFit = ThermalTrajectoryPolicy.assess(
            currentTemperature: 66,
            predictedTemperature30s: 72,
            slopePerMinute: 5,
            confidence: 0.30
        )
        XCTAssertFalse(weakFit.isActivelyAnticipating)

        let cooling = ThermalTrajectoryPolicy.assess(
            currentTemperature: 70,
            predictedTemperature30s: 67,
            slopePerMinute: -6,
            confidence: 0.98
        )
        XCTAssertFalse(cooling.isActivelyAnticipating)
    }

    func testAdaptiveControllerFiltersFirstSampleAndRespondsToRealTrend() {
        let controller = ThermalAIController()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let firstTarget = controller.computeTargetSpeed(
            currentTemp: 60,
            minRPM: 2_000,
            maxRPM: 6_000,
            now: start
        )
        XCTAssertEqual(controller.filteredSlopePerSecond, 0, accuracy: 0.000_001)

        let risingTarget = controller.computeTargetSpeed(
            currentTemp: 61,
            minRPM: 2_000,
            maxRPM: 6_000,
            now: start.addingTimeInterval(4)
        )
        XCTAssertEqual(controller.filteredSlopePerSecond, 0.0875, accuracy: 0.000_001)
        XCTAssertGreaterThan(risingTarget, firstTarget)
    }

    func testAdaptiveControllerUsesBoundedTrajectoryFloorAndFailsSafe() {
        let controller = ThermalAIController()
        let target = controller.computeTargetSpeed(
            currentTemp: 50,
            minRPM: 2_000,
            maxRPM: 6_000,
            trajectoryFloorFraction: 0.40,
            trajectorySlopePerSecond: 0.08,
            trajectoryConfidence: 0.90,
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertGreaterThanOrEqual(target, 3_600)
        XCTAssertEqual(
            controller.computeTargetSpeed(
                currentTemp: .nan,
                minRPM: 2_000,
                maxRPM: 6_000
            ),
            6_000
        )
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
            isOnExternalPower: false,
            currentTemp: 90
        )

        XCTAssertEqual(budget.maxRPMFraction, 1)
        XCTAssertEqual(budget.preRampFraction, 1)
        XCTAssertLessThan(budget.comfortTempOffset, 0)

        let invalidSensorBudget = ThermalBudgetManager.calculate(
            batteryLevel: .nan,
            isOnExternalPower: false,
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
        XCTAssertTrue(FanWatchdogPolicy.shouldRestoreAutomatic(
            manualFanCount: 1,
            elapsed: -1
        ))
        XCTAssertTrue(FanWatchdogPolicy.shouldRestoreAutomatic(
            manualFanCount: 1,
            elapsed: .nan
        ))
        XCTAssertTrue(FanWatchdogPolicy.shouldRestoreAutomatic(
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

    func testFanRPMRangeRejectsMalformedHardwareAndClampsSafeTargets() {
        XCTAssertTrue(FanRPMRangePolicy.isValid(minimumRPM: 1_000, maximumRPM: 6_000))
        XCTAssertFalse(FanRPMRangePolicy.isValid(minimumRPM: 6_000, maximumRPM: 1_000))
        XCTAssertFalse(FanRPMRangePolicy.isValid(minimumRPM: -.infinity, maximumRPM: 6_000))
        XCTAssertNil(FanRPMRangePolicy.clamped(3_000, minimumRPM: 6_000, maximumRPM: 1_000))
        XCTAssertEqual(
            FanRPMRangePolicy.clamped(100, minimumRPM: 1_000, maximumRPM: 6_000),
            1_000
        )
        XCTAssertEqual(
            FanRPMRangePolicy.clamped(7_000, minimumRPM: 1_000, maximumRPM: 6_000),
            6_000
        )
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

    func testPrivilegedHelperBundleLayoutAcceptsStandardMacOSLocation() {
        let helper = URL(fileURLWithPath: "/Applications/VentiladorMacOS.app/Contents/MacOS/\(FanControlXPC.helperIdentifier)")
        XCTAssertEqual(
            FanControlBundleLayout.mainExecutableURL(forHelperExecutable: helper)?.path,
            "/Applications/VentiladorMacOS.app/Contents/MacOS/VentiladorMacOS"
        )
    }

    func testServiceManagementRecoveryOnlyRefreshesKnownRegistrationErrors() {
        let invalidSignature = NSError(
            domain: SMAppServiceErrorDomain,
            code: Int(kSMErrorInvalidSignature)
        )
        let invalidPlist = NSError(
            domain: SMAppServiceErrorDomain,
            code: Int(kSMErrorInvalidPlist)
        )
        let denied = NSError(
            domain: SMAppServiceErrorDomain,
            code: Int(kSMErrorLaunchDeniedByUser)
        )
        let unrelated = NSError(domain: NSCocoaErrorDomain, code: 1)

        XCTAssertTrue(SMAppServiceRecoveryPolicy.shouldRefreshRegistration(invalidSignature))
        XCTAssertTrue(SMAppServiceRecoveryPolicy.shouldRefreshRegistration(invalidPlist))
        XCTAssertFalse(SMAppServiceRecoveryPolicy.shouldRefreshRegistration(denied))
        XCTAssertFalse(SMAppServiceRecoveryPolicy.shouldRefreshRegistration(unrelated))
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
            observedForceBit: nil,
            forceKeyConfirmedAbsent: true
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
            hardwareCalibration: MacModelThermalCalibrationPolicy.profile(
                modelIdentifier: "TestMac",
                fanCount: 1,
                historicalRiskScore: 0,
                ambientOffset: 0
            ),
            controlEvaluation: .empty,
            adaptiveSafetyFallbackActive: false,
            maximumProcessRSSMB: 0,
            activeWorkloadCPUFraction: 0,
            gpuWorkloadEvidence: false,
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
            TemperatureSensor(id: "HID_cpu", name: "CPU", category: .cpu, temperature: 60, icon: "cpu"),
            TemperatureSensor(id: "HID_gpu", name: "GPU", category: .gpu, temperature: 72, icon: "gpu")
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

    func testCompatibilityRequiresMacOS27OrLater() {
        XCTAssertFalse(SystemCompatibilityReport.supports(osMajorVersion: 26))
        XCTAssertTrue(SystemCompatibilityReport.supports(osMajorVersion: 27))
        XCTAssertTrue(SystemCompatibilityReport.supports(osMajorVersion: 28))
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
        XCTAssertFalse(agreement.contains("Foundation Models"))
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
        XCTAssertEqual("%d %% Progreso de muestras IA".localized(87), "87% AI sample progress")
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
    func testGamerActivationAppliesToEveryFanAndSelectsItsProfile() {
        let monitor = FanMonitorService(previewMode: true)

        monitor.activateGamerMode()

        XCTAssertTrue(monitor.isThermalTelemetryFresh)
        XCTAssertFalse(monitor.fans.isEmpty)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .gamer })
        XCTAssertTrue(monitor.fans.allSatisfy { $0.targetRPM != nil })
        XCTAssertEqual(monitor.profileStore.selectedProfile?.name, "Gamer")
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
            isOnExternalPower: false,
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
            isOnExternalPower: false,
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
            isOnExternalPower: false,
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
            isOnExternalPower: false,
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
            isOnExternalPower: false,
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
            isOnExternalPower: false,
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
            isOnExternalPower: false,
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
            isOnExternalPower: false,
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
            isOnExternalPower: false,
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
            isOnExternalPower: false,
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
            isOnExternalPower: true,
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
            isOnExternalPower: true,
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
        let store = CoolingProfileStore(persistenceEnabled: false)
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
            TemperatureSensor(id: "HID_cpu-1", name: "CPU 1", category: .cpu, temperature: 65, icon: "cpu"),
            TemperatureSensor(id: "HID_gpu-1", name: "GPU 1", category: .gpu, temperature: 55, icon: "square.stack.3d.up.fill"),
            TemperatureSensor(id: "HID_bat-1", name: "Batería", category: .battery, temperature: 33, icon: "battery.100")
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
        XCTAssertTrue(ProcessTreeInspectionPolicy.isLikelyTranslatedGameExecutable(
            "Hellblade2-Win64-Shipping.exe"
        ))
        XCTAssertTrue(ProcessTreeInspectionPolicy.isGamingOrEmulator(
            bundleID: nil,
            localizedName: "Hellblade2-Win64-Shipping.exe"
        ))
        XCTAssertFalse(ProcessTreeInspectionPolicy.isLikelyTranslatedGameExecutable(
            "winedevice.exe"
        ))
        XCTAssertFalse(ProcessTreeInspectionPolicy.isLikelyTranslatedGameExecutable(
            "explorer.exe"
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
            predictionHorizon: 30,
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
            predictionHorizon: 30,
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
            predictionHorizon: 25,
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
        for _ in 0..<50 {
            network.train(features: features, targetTempCelsius: targetTemp)
        }

        let trainedPred = network.predict(features: features)
        XCTAssertTrue(trainedPred.isFinite)
        XCTAssertGreaterThan(network.trainingSampleCount, 0)
        XCTAssertLessThan(abs(trainedPred - targetTemp), abs(initialPred - targetTemp), "Trained neural network should move closer to target")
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

        let risingClassification = AutonomousWorkloadClassifier.classify(
            activeBundleIDs: ["com.apple.finder"],
            appNames: ["com.apple.finder": "Finder"],
            totalGameOrHeavyCPU: 2.0,
            maxProcessRSSMB: 80.0,
            gpuTemperature: 40.0,
            cpuTemperature: 45.0,
            thermalSlope: 0.06
        )
        XCTAssertEqual(risingClassification.category, .productivity)
    }

    func testNeuralTelemetryPublishesOnlyMeaningfulChanges() {
        let baseline = AutonomousWorkloadClassification(
            category: .productivity,
            confidence: 0.75,
            primaryProcessName: "Safari",
            reason: "Carga ligera",
            isHeuristicallyBoosted: false
        )
        let noise = AutonomousWorkloadClassification(
            category: .productivity,
            confidence: 0.76,
            primaryProcessName: "Safari",
            reason: "CPU cambió mínimamente",
            isHeuristicallyBoosted: false
        )
        XCTAssertFalse(NeuralTelemetryPublicationPolicy.shouldPublishWorkload(
            previous: baseline,
            next: noise
        ))
        XCTAssertTrue(NeuralTelemetryPublicationPolicy.shouldPublishWorkload(
            previous: baseline,
            next: AutonomousWorkloadClassification(
                category: .heavyCompute,
                confidence: 0.90,
                primaryProcessName: "Xcode",
                reason: "Compilación",
                isHeuristicallyBoosted: false
            )
        ))
        XCTAssertFalse(NeuralTelemetryPublicationPolicy.shouldPublishPeak(
            previous: 70,
            next: 70.1
        ))
        XCTAssertTrue(NeuralTelemetryPublicationPolicy.shouldPublishPeak(
            previous: 70,
            next: 70.3
        ))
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
        XCTAssertLessThan(out3.confidence, out2.confidence)

        let out4 = filter.update(raw: idle)
        XCTAssertEqual(out4.category, .gaming3D)
        XCTAssertLessThan(out4.confidence, out3.confidence)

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
        profile.avgTimeToHeat = 60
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
        XCTAssertEqual(ProcessMonitoringPolicy.interval(
            isPresentationActive: false,
            isBatteryPowered: false,
            hasTranslationLayer: true
        ), 8)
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

    func testCriticalFreshnessRejectsAmbientWhenCPUOrGPUIsStale() {
        let now = Date()
        let sensors = [
            TemperatureSensor(id: "Tp00", name: "CPU", category: .cpu, temperature: 70, icon: "cpu"),
            TemperatureSensor(id: "Tg00", name: "GPU", category: .gpu, temperature: 66, icon: "square.stack.3d.up.fill"),
            TemperatureSensor(id: "TA0P", name: "Ambient", category: .ambient, temperature: 28, icon: "thermometer")
        ]
        let staleCritical = CriticalSensorFreshnessPolicy.assess(
            sensors: sensors,
            lastSuccessfulReadByID: ["TA0P": now],
            consecutiveFailuresByID: ["Tp00": 3, "Tg00": 3],
            now: now,
            hasControlledFans: true
        )
        XCTAssertFalse(staleCritical.hasFreshControlSignal)
        XCTAssertEqual(staleCritical.staleRequiredCategories, [.cpu, .gpu])

        let recovered = CriticalSensorFreshnessPolicy.assess(
            sensors: sensors,
            lastSuccessfulReadByID: ["Tp00": now, "Tg00": now, "TA0P": now],
            consecutiveFailuresByID: [:],
            now: now,
            hasControlledFans: true
        )
        XCTAssertTrue(recovered.hasFreshControlSignal)
    }

    func testCriticalFreshnessAcceptsOneFreshSensorPerRequiredCategory() {
        let now = Date()
        let sensors = [
            TemperatureSensor(id: "Tp00", name: "CPU 0", category: .cpu, temperature: 60, icon: "cpu"),
            TemperatureSensor(id: "Tp01", name: "CPU 1", category: .cpu, temperature: 62, icon: "cpu"),
            TemperatureSensor(id: "Tg00", name: "GPU", category: .gpu, temperature: 58, icon: "gpu")
        ]
        let assessment = CriticalSensorFreshnessPolicy.assess(
            sensors: sensors,
            lastSuccessfulReadByID: ["Tp01": now, "Tg00": now],
            consecutiveFailuresByID: ["Tp00": 3],
            now: now,
            hasControlledFans: true
        )
        XCTAssertTrue(assessment.hasFreshControlSignal)
        XCTAssertTrue(assessment.staleSensorIDs.contains("Tp00"))
        XCTAssertFalse(assessment.staleRequiredCategories.contains(.cpu))
    }

    func testSMCFaultSimulatorRequiresExplicitDoubleGateAndDropsCriticalSensors() {
        XCTAssertNil(SMCFaultSimulator.explicitlyEnabled(
            arguments: ["VentiladorMacOS"],
            environment: ["VENTILADOR_SMC_FAULT_SCENARIO": "missing-critical"]
        ))
        var simulator = SMCFaultSimulator.explicitlyEnabled(
            arguments: ["VentiladorMacOS", "--simulate-smc-faults"],
            environment: ["VENTILADOR_SMC_FAULT_SCENARIO": "missing-critical"]
        )
        XCTAssertNotNil(simulator)
        let transformed = simulator?.transform(
            sensorIDs: ["cpu", "ambient"],
            categoriesByID: ["cpu": .cpu, "ambient": .ambient],
            values: [72, 29]
        )
        XCTAssertNil(transformed?[0])
        XCTAssertEqual(transformed?[1], 29)
    }

    func testMacModelCalibrationIsPreventiveAndBounded() {
        let calibration = MacModelThermalCalibrationPolicy.profile(
            modelIdentifier: "MacBookPro18,3",
            fanCount: 2,
            historicalRiskScore: 0.8,
            ambientOffset: 4
        )
        XCTAssertEqual(calibration.family, .macBookPro)
        XCTAssertGreaterThan(calibration.aggressiveness, 1.08)
        XCTAssertLessThanOrEqual(calibration.aggressiveness, 1.20)
        XCTAssertGreaterThan(calibration.coordinationStrength, 0)

        let fan = Fan(id: 0, name: "Left", actualRPM: 2_000, minimumRPM: 2_000, maximumRPM: 6_000, targetRPM: nil, mode: .smart)
        let adjusted = MacModelThermalCalibrationPolicy.adjustedTargetRPM(
            3_000,
            fan: fan,
            calibration: calibration,
            controlTemperature: 65
        )
        XCTAssertGreaterThan(adjusted, 3_000)
        XCTAssertLessThanOrEqual(adjusted, 6_000)
    }

    func testMultiFanCoordinationUsesProtectiveCommonFractionAndHelpsLaggingFan() {
        let fans = [
            Fan(id: 0, name: "Left", actualRPM: 2_200, minimumRPM: 2_000, maximumRPM: 6_000, targetRPM: nil, mode: .smart),
            Fan(id: 1, name: "Right", actualRPM: 4_000, minimumRPM: 2_000, maximumRPM: 6_000, targetRPM: nil, mode: .smart)
        ]
        let targets = MultiFanCoordinationPolicy.coordinatedTargets(
            fans: fans,
            requestedTargets: [0: 3_200, 1: 4_000],
            strength: 1
        )
        XCTAssertGreaterThan(targets[0] ?? 0, targets[1] ?? 0)
        XCTAssertGreaterThanOrEqual(targets[1] ?? 0, 4_000)
        XCTAssertLessThanOrEqual(targets[0] ?? .infinity, 6_000)
    }

    func testShadowEvaluationDetectsRepeatedForecastError() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var evaluator = ThermalControlEvaluator()
        for index in 0..<35 {
            evaluator.record(
                timestamp: start.addingTimeInterval(Double(index) * 3),
                temperature: 50,
                activeTargetRPM: 3_000,
                shadowTargetRPM: 3_200,
                predictedTemperature30s: 80
            )
        }
        XCTAssertGreaterThanOrEqual(evaluator.summary.matchedForecastCount, 6)
        XCTAssertEqual(evaluator.summary.forecastMAECelsius ?? 0, 30, accuracy: 0.001)
        XCTAssertTrue(evaluator.summary.recommendsConservativeFallback)
    }

    func testShadowEvaluationDetectsTargetHunting() {
        let start = Date(timeIntervalSinceReferenceDate: 2_000)
        var evaluator = ThermalControlEvaluator()
        for index in 0..<30 {
            evaluator.record(
                timestamp: start.addingTimeInterval(Double(index) * 3),
                temperature: 60,
                activeTargetRPM: index.isMultiple(of: 2) ? 2_500 : 4_500,
                shadowTargetRPM: 3_200,
                predictedTemperature30s: nil
            )
        }
        XCTAssertGreaterThan(evaluator.summary.targetOscillationRate, 0.9)
        XCTAssertTrue(evaluator.summary.recommendsConservativeFallback)
    }

    func testShadowPolicyRespondsToCredibleRiseAndStaysWithinFanLimits() {
        let fan = Fan(id: 0, name: "Fan", actualRPM: 2_000, minimumRPM: 2_000, maximumRPM: 6_000, targetRPM: nil, mode: .smart)
        let calibration = MacModelThermalCalibrationPolicy.profile(
            modelIdentifier: "Macmini10,1",
            fanCount: 1,
            historicalRiskScore: 0,
            ambientOffset: 0
        )
        let stable = ShadowControlPolicy.targetRPM(
            temperature: 65,
            slopePerMinute: 0,
            forecastConfidence: 0.9,
            isHeavyWorkload: false,
            fan: fan,
            calibration: calibration
        )
        let rising = ShadowControlPolicy.targetRPM(
            temperature: 65,
            slopePerMinute: 5,
            forecastConfidence: 0.9,
            isHeavyWorkload: true,
            fan: fan,
            calibration: calibration
        )
        XCTAssertGreaterThan(rising, stable)
        XCTAssertGreaterThanOrEqual(stable, fan.minimumRPM)
        XCTAssertLessThanOrEqual(rising, fan.maximumRPM)
    }

    func testResourceAwareClassifierUsesRealMemoryAndGPUEvidence() {
        let localAI = AutonomousWorkloadClassifier.classify(
            activeBundleIDs: ["com.example.worker"],
            appNames: ["com.example.worker": "Worker"],
            totalGameOrHeavyCPU: 100,
            maxProcessRSSMB: 4_500,
            gpuTemperature: 52,
            cpuTemperature: 62,
            thermalSlope: 0.01
        )
        XCTAssertEqual(localAI.category, .localAI)

        let metal = AutonomousWorkloadClassifier.classify(
            activeBundleIDs: ["com.example.renderer"],
            appNames: ["com.example.renderer": "Renderer"],
            totalGameOrHeavyCPU: 80,
            maxProcessRSSMB: 900,
            gpuTemperature: 70,
            cpuTemperature: 65,
            thermalSlope: 0.02,
            gpuWorkloadEvidence: true
        )
        XCTAssertEqual(metal.category, .heavyCompute)
        XCTAssertTrue(metal.isHeuristicallyBoosted)
    }

    func testHiddenPreviewPerformanceBudgetRejectsRegression() {
        XCTAssertTrue(RuntimePerformanceRegressionPolicy.passesHiddenPreviewBudget(
            [0, 0.1, 0, 0.2, 0, 0.1]
        ))
        XCTAssertFalse(RuntimePerformanceRegressionPolicy.passesHiddenPreviewBudget(
            [0, 0, 4.0, 0, 0, 0]
        ))
        XCTAssertFalse(RuntimePerformanceRegressionPolicy.passesHiddenPreviewBudget([0, 0]))
    }










    func testTargetRPMStabilizerEnforcesDeadbandAndDwellTime() {
        var stabilizer = TargetRPMStabilizer(deadbandRPM: 120, minimumDwellTime: 25)
        let t0 = Date(timeIntervalSinceReferenceDate: 10_000)

        // Initial target
        let initial = stabilizer.update(rawTarget: 3_000, now: t0)
        XCTAssertEqual(initial, 3_000)

        // Minor change within deadband (3_080 is only +80 RPM -> within 120 RPM deadband)
        let deadbandIgnored = stabilizer.update(rawTarget: 3_080, now: t0.addingTimeInterval(2))
        XCTAssertEqual(deadbandIgnored, 3_000)

        // Significant step up (+500 RPM) takes effect immediately and sets dwell plateau
        let steppedUp = stabilizer.update(rawTarget: 3_500, now: t0.addingTimeInterval(4))
        XCTAssertEqual(steppedUp, 3_500)

        // Step down attempted at 10s (only 6s into 25s dwell window): must HOLD plateau
        let heldPlateau = stabilizer.update(rawTarget: 2_800, now: t0.addingTimeInterval(10))
        XCTAssertEqual(heldPlateau, 3_500)

        // Step down attempted at 20s (16s into 25s dwell window): must still HOLD plateau
        let stillHeld = stabilizer.update(rawTarget: 2_800, now: t0.addingTimeInterval(20))
        XCTAssertEqual(stillHeld, 3_500)

        // Step down attempted at 30s (26s into dwell window -> expired): allowed to step down
        let released = stabilizer.update(rawTarget: 2_800, now: t0.addingTimeInterval(30))
        XCTAssertEqual(released, 2_800)

        // Emergency override ignores dwell time and applies immediately
        let emergency = stabilizer.update(rawTarget: 5_500, emergencyOverride: true, now: t0.addingTimeInterval(31))
        XCTAssertEqual(emergency, 5_500)
    }

    func testThermalInertiaFilterDampensTransientSpikes() {
        var filter = ThermalInertiaFilter(initialTemperature: 55.0)

        // A single 1-second spike to 85°C should be dampened by heatsink thermal mass (alpha = 0.25)
        let dampened = filter.update(rawTemperature: 85.0)
        // 0.25 * 85 + 0.75 * 55 = 21.25 + 41.25 = 62.5
        XCTAssertEqual(dampened, 62.5, accuracy: 0.01)

        // Emergency temperature >= 90°C passes through immediately (alpha = 1.0)
        let emergency = filter.update(rawTemperature: 92.0)
        XCTAssertEqual(emergency, 92.0, accuracy: 0.01)
    }


    @MainActor
    func testWindowDragViewConfiguresWindowAndAllowsDragging() {
        let dragView = WindowDragView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        XCTAssertTrue(dragView.mouseDownCanMoveWindow)
        XCTAssertTrue(dragView.acceptsFirstMouse(for: nil))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        XCTAssertFalse(window.isMovableByWindowBackground)

        window.contentView?.addSubview(dragView)
        dragView.viewDidMoveToWindow()
        XCTAssertTrue(window.isMovableByWindowBackground)
    }

    @MainActor
    func testAppDelegateOpenDashboardInvokesHandler() {
        var handlerCalled = false
        let originalHandler = AppDelegate.openDashboardHandler
        defer { AppDelegate.openDashboardHandler = originalHandler }

        AppDelegate.openDashboardHandler = {
            handlerCalled = true
        }

        AppDelegate.openDashboard()
        XCTAssertTrue(handlerCalled)

        // Test with nil handler does not crash
        AppDelegate.openDashboardHandler = nil
        AppDelegate.openDashboard()
    }

    func testMenuCommandsAndModesLocalization() {
        LanguageManager.shared.selectedLanguage = .es
        XCTAssertEqual("Ventilador".localized, "Ventilador")
        XCTAssertEqual("Abrir panel de control".localized, "Abrir panel de control")
        XCTAssertEqual("Panel de control".localized, "Panel de control")
        XCTAssertEqual("Modo Auto".localized, "Modo Auto")
        XCTAssertEqual("Modo Inteligente".localized, "Modo Inteligente")
        XCTAssertEqual("Modo Manual (50 %)".localized, "Modo Manual (50 %)")
        XCTAssertEqual("Modo Manual (Máximo)".localized, "Modo Manual (Máximo)")

        LanguageManager.shared.selectedLanguage = .en
        XCTAssertEqual("Ventilador".localized, "Fan")
        XCTAssertEqual("Abrir panel de control".localized, "Open Control Deck")
        XCTAssertEqual("Panel de control".localized, "Control Deck")
        XCTAssertEqual("Modo Auto".localized, "Auto Mode")
        XCTAssertEqual("Modo Inteligente".localized, "Smart Mode")
        XCTAssertEqual("Modo Manual (50 %)".localized, "Manual Mode (50%)")
        XCTAssertEqual("Modo Manual (Máximo)".localized, "Manual Mode (Maximum)")

        LanguageManager.shared.selectedLanguage = .fr
        XCTAssertEqual("Ventilador".localized, "Ventilateur")

        LanguageManager.shared.selectedLanguage = .de
        XCTAssertEqual("Ventilador".localized, "Lüfter")

        LanguageManager.shared.selectedLanguage = .ja
        XCTAssertEqual("Ventilador".localized, "ファン")

        LanguageManager.shared.selectedLanguage = .zh
        XCTAssertEqual("Ventilador".localized, "风扇")

        LanguageManager.shared.selectedLanguage = .it
        XCTAssertEqual("Ventilador".localized, "Ventola")

        LanguageManager.shared.selectedLanguage = .auto
    }

    @MainActor
    func testHapticFeedbackPerformsCleanly() {
        HapticFeedback.performAlignment()
        HapticFeedback.performLevelChange()
    }

    func testCSVFieldSplittingHandlesQuotesAndCommas() {
        let plain = "2026-10-09T00:00:00.000Z,45.50,50.00"
        XCTAssertEqual(PersistentThermalHistory.splitCSVFields(plain), ["2026-10-09T00:00:00.000Z", "45.50", "50.00"])

        let quotedWithComma = "\"2026-10-09T00:00:00.000Z\",\"45.50\",\"col1,col2\""
        XCTAssertEqual(PersistentThermalHistory.splitCSVFields(quotedWithComma), ["2026-10-09T00:00:00.000Z", "45.50", "col1,col2"])

        let escapedQuote = "\"col with \"\"nested\"\" quote\",val2"
        XCTAssertEqual(PersistentThermalHistory.splitCSVFields(escapedQuote), ["col with \"nested\" quote", "val2"])
    }

    @MainActor
    func testAdaptiveLearningEngineExportIncludesMacModel() {
        let engine = AdaptiveLearningEngine()
        let json = engine.exportAsJSON()
        XCTAssertNotNil(json)
        if let json {
            XCTAssertTrue(json.contains("macModel"))
            XCTAssertTrue(json.contains("appVersion"))
        }
    }

    func testAppLanguagePromptLanguageNames() {
        XCTAssertEqual(AppLanguage.en.promptLanguageName, "English")
        XCTAssertEqual(AppLanguage.es.promptLanguageName, "Spanish")
        XCTAssertEqual(AppLanguage.zh.promptLanguageName, "Simplified Chinese")
        XCTAssertEqual(AppLanguage.fr.promptLanguageName, "French")
        XCTAssertEqual(AppLanguage.de.promptLanguageName, "German")
        XCTAssertEqual(AppLanguage.pt.promptLanguageName, "Portuguese")
        XCTAssertEqual(AppLanguage.it.promptLanguageName, "Italian")
        XCTAssertEqual(AppLanguage.ja.promptLanguageName, "Japanese")
        XCTAssertFalse(AppLanguage.auto.promptLanguageName.isEmpty)
    }

    @MainActor
    func testAmbientBaselineCalibratorLowerBoundClamping() {
        let calibrator = AmbientBaselineCalibrator()
        for _ in 0..<30 {
            calibrator.update(currentTemp: 10.0, isHeavyAppActive: false, isAnyFanAboveMinimum: false)
        }
        XCTAssertGreaterThanOrEqual(calibrator.calibratedIdleTemp, 10.0)
    }

    func testLinearForecastSecondsToThresholdRecentCutoffAndCap() {
        let now = Date()
        var history: [(date: Date, temperature: Double)] = []
        for i in 0..<20 {
            let date = now.addingTimeInterval(Double(i - 20) * 2)
            let temp = 40.0 + Double(i) * 1.0
            history.append((date: date, temperature: temp))
        }

        let seconds = LinearRegressionForecaster.secondsToThreshold(
            history: history,
            threshold: 70.0,
            now: now
        )
        XCTAssertNotNil(seconds)
        if let seconds {
            XCTAssertGreaterThan(seconds, 0)
            XCTAssertLessThanOrEqual(seconds, 7200)
        }

        XCTAssertNil(LinearRegressionForecaster.secondsToThreshold(history: history, threshold: .nan, now: now))
        XCTAssertNil(LinearRegressionForecaster.secondsToThreshold(history: history, threshold: .infinity, now: now))

        let zeroSeconds = LinearRegressionForecaster.secondsToThreshold(
            history: history,
            threshold: 50.0,
            now: now
        )
        XCTAssertEqual(zeroSeconds, 0)
    }

    @MainActor
    func testThermalAlertServiceRejectsNonFiniteInputs() {
        let alert = ThermalAlertService(previewMode: true)
        alert.evaluate(composite: .nan, maximum: .nan, decision: nil)
        alert.evaluate(composite: .infinity, maximum: .infinity, decision: nil)
        alert.evaluate(composite: -.infinity, maximum: 50.0, decision: "Normal")
        XCTAssertEqual(alert.threshold, 85)
    }



    @MainActor
    func testAmbientBaselineCalibratorResetBaselineClearsAllState() {
        let calibrator = AmbientBaselineCalibrator()
        for _ in 0..<30 {
            calibrator.update(currentTemp: 48.0, isHeavyAppActive: false, isAnyFanAboveMinimum: false)
        }
        XCTAssertGreaterThan(calibrator.calibratedIdleTemp, 40.0)
        calibrator.resetBaseline()
        XCTAssertEqual(calibrator.calibratedIdleTemp, 38.0)
        XCTAssertEqual(calibrator.ambientOffset, 0.0)
        XCTAssertFalse(calibrator.isHotEnvironment)
    }


    func testLinearForecastSecondsToThresholdRejectsSubTwentyDegrees() {
        let now = Date()
        var history: [(date: Date, temperature: Double)] = []
        for i in 0..<20 {
            let date = now.addingTimeInterval(Double(i - 20) * 2)
            let temp = 40.0 + Double(i) * 1.0
            history.append((date: date, temperature: temp))
        }
        XCTAssertNil(LinearRegressionForecaster.secondsToThreshold(history: history, threshold: 10.0, now: now))
        XCTAssertNil(LinearRegressionForecaster.secondsToThreshold(history: history, threshold: -5.0, now: now))
        XCTAssertNotNil(LinearRegressionForecaster.secondsToThreshold(history: history, threshold: 65.0, now: now))
    }

    func testLinearRegressionForecasterFitVectorizedSemantics() {
        let perfectPoints: [(Double, Double)] = [(0, 10), (1, 12), (2, 14), (3, 16)]
        let perfectFit = LinearRegressionForecaster.fit(perfectPoints)
        XCTAssertEqual(perfectFit.m, 2.0, accuracy: 1e-6)
        XCTAssertEqual(perfectFit.b, 10.0, accuracy: 1e-6)
        XCTAssertEqual(perfectFit.r2, 1.0, accuracy: 1e-6)

        let flatPoints: [(Double, Double)] = [(0, 50), (1, 50), (2, 50)]
        let flatFit = LinearRegressionForecaster.fit(flatPoints)
        XCTAssertEqual(flatFit.m, 0.0, accuracy: 1e-6)
        XCTAssertEqual(flatFit.b, 50.0, accuracy: 1e-6)
        XCTAssertEqual(flatFit.r2, 0.0, accuracy: 1e-6)

        let fewPoints: [(Double, Double)] = [(0, 45), (1, 55)]
        let fewFit = LinearRegressionForecaster.fit(fewPoints)
        XCTAssertEqual(fewFit.m, 0.0)
        XCTAssertEqual(fewFit.b, 55.0)
        XCTAssertEqual(fewFit.r2, 0.0)

        let nanPoints: [(Double, Double)] = [
            (0, 10),
            (Double.nan, 20),
            (1, 12),
            (2, Double.infinity),
            (2, 14)
        ]
        let nanFit = LinearRegressionForecaster.fit(nanPoints)
        XCTAssertEqual(nanFit.m, 2.0, accuracy: 1e-6)
        XCTAssertEqual(nanFit.b, 10.0, accuracy: 1e-6)
        XCTAssertEqual(nanFit.r2, 1.0, accuracy: 1e-6)
    }

    func testSplitCSVFieldsZeroAllocationHandlesComplexCSV() {
        let empty = ""
        XCTAssertEqual(PersistentThermalHistory.splitCSVFields(empty), [""])

        let trailingComma = "a,b,"
        XCTAssertEqual(PersistentThermalHistory.splitCSVFields(trailingComma), ["a", "b", ""])

        let complexQuotes = "\"a\",\"b,c\",\"d\"\"e\"\"f\""
        XCTAssertEqual(PersistentThermalHistory.splitCSVFields(complexQuotes), ["a", "b,c", "d\"e\"f"])

        // Attack edge cases: CRLF line endings
        let crlfLine = "alpha,beta\r"
        XCTAssertEqual(PersistentThermalHistory.splitCSVFields(crlfLine), ["alpha", "beta"])

        // Attack edge cases: Quote inside unquoted field
        let quoteInside = "hello\"world,123"
        XCTAssertEqual(PersistentThermalHistory.splitCSVFields(quoteInside), ["hello\"world", "123"])

        // Attack edge cases: Empty quoted fields at start and end
        let emptyQuoted = "\"\",middle,\"\""
        XCTAssertEqual(PersistentThermalHistory.splitCSVFields(emptyQuoted), ["", "middle", ""])

        // Standard unquoted row
        let standardRow = "2026-10-09T12:00:00Z,45.2,50.1,auto"
        XCTAssertEqual(PersistentThermalHistory.splitCSVFields(standardRow), ["2026-10-09T12:00:00Z", "45.2", "50.1", "auto"])
    }

    func testLinearRegressionForecasterFitZeroAndSmallPointCounts() {
        let emptyFit = LinearRegressionForecaster.fit([])
        XCTAssertEqual(emptyFit.m, 0.0)
        XCTAssertEqual(emptyFit.b, 40.0)
        XCTAssertEqual(emptyFit.r2, 0.0)

        let singleFit = LinearRegressionForecaster.fit([(10.0, 52.0)])
        XCTAssertEqual(singleFit.m, 0.0)
        XCTAssertEqual(singleFit.b, 52.0)
        XCTAssertEqual(singleFit.r2, 0.0)

        let twoPointFit = LinearRegressionForecaster.fit([(0.0, 30.0), (1.0, 60.0)])
        XCTAssertEqual(twoPointFit.m, 0.0)
        XCTAssertEqual(twoPointFit.b, 60.0)
        XCTAssertEqual(twoPointFit.r2, 0.0)
    }

    @MainActor
    func testRemovedMenuBarIconChoicesCannotSurviveThePreviousMigration() throws {
        let suiteName = "MenuBarIconMigrationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: "showMenuBarTemp")
        defaults.set(true, forKey: "showMenuBarFanSpeed")
        defaults.set(false, forKey: "showMenuBarIcon")
        for previousStyle in ["brandTurbine", "system", "appIcon", "unknown"] {
            defaults.set(previousStyle, forKey: "menuBarIconStyle")
            defaults.set(1, forKey: "menuBarOfficialIconMigrationVersion")

            MenuBarIconPreferences.removeLegacyStyleSelection(in: defaults)

            XCTAssertNil(defaults.object(forKey: "menuBarIconStyle"))
            XCTAssertNil(defaults.object(forKey: "menuBarOfficialIconMigrationVersion"))
            XCTAssertFalse(defaults.bool(forKey: "showMenuBarTemp"))
            XCTAssertTrue(defaults.bool(forKey: "showMenuBarFanSpeed"))
            XCTAssertFalse(defaults.bool(forKey: "showMenuBarIcon"))
        }
    }

    @MainActor
    func testMenuBarGlyphPreservesTheOfficialHalftoneAtBothScales() throws {
        let template = try XCTUnwrap(MenuBarTemplateImageProvider.templateImage)
        XCTAssertTrue(template.isTemplate, "The official fan must adapt to the system's menu bar appearance")
        XCTAssertEqual(template.size.width, 16.0, accuracy: 0.01)
        XCTAssertEqual(template.size.height, 16.0, accuracy: 0.01)
        let bitmaps = template.representations.compactMap { $0 as? NSBitmapImageRep }
        XCTAssertEqual(Set(bitmaps.map(\.pixelsWide)), [16, 32])
        var coverage: [Double] = []
        for bitmap in bitmaps {
            let side = bitmap.pixelsWide
            XCTAssertEqual(bitmap.pixelsHigh, side)
            let reference = try officialHalftoneReference(pixelSide: side)
            var totalAlpha = 0.0
            var totalError = 0.0
            var maximumError = 0.0
            for y in 0..<side {
                for x in 0..<side {
                    let actualAlpha = try XCTUnwrap(bitmap.colorAt(x: x, y: y)).alphaComponent
                    let referenceAlpha = try XCTUnwrap(reference.colorAt(x: x, y: y)).alphaComponent
                    let error = abs(actualAlpha - referenceAlpha)
                    totalAlpha += actualAlpha
                    totalError += error
                    maximumError = max(maximumError, error)
                }
            }
            let meanAlpha = totalAlpha / Double(side * side)
            coverage.append(meanAlpha)
            XCTAssertGreaterThan(meanAlpha, 0.08)
            XCTAssertLessThan(meanAlpha, 0.25, "The official fade must not become a filled silhouette")
            XCTAssertLessThanOrEqual(totalError / Double(side * side), 0.02,
                                     "Preserve the original dots and fade instead of filling or boosting their opacity")
            XCTAssertLessThanOrEqual(maximumError, 0.08,
                                     "A local change to the official gradient must not hide inside the global average")
            for (x, y) in [(0, 0), (side - 1, 0), (0, side - 1), (side - 1, side - 1)] {
                XCTAssertLessThan(try XCTUnwrap(bitmap.colorAt(x: x, y: y)).alphaComponent, 0.02)
            }
            if let directory = ProcessInfo.processInfo.environment["VENTILADOR_ICON_QA_DIRECTORY"] {
                let output = URL(fileURLWithPath: directory, isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: output.appendingPathComponent("menu-fan-\(side).png"))
            }
        }
        if coverage.count == 2 {
            XCTAssertEqual(coverage[0], coverage[1], accuracy: 0.08,
                           "Retina must preserve the fan's size and weight instead of drawing into one quarter of the bitmap")
        }
    }

    @MainActor
    func testApplicationIconImageProviderLoadsAppIcon() {
        let appIcon = ApplicationIconImageProvider.image
        XCTAssertNotNil(appIcon, "ApplicationIconImageProvider must successfully load app icon or fallback")
    }

    @MainActor
    private func officialHalftoneReference(pixelSide: Int) throws -> NSBitmapImageRep {
        // Independent reference from the checked-in logo, without using any
        // production image provider or its crop/processing implementation.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try XCTUnwrap(NSImage(contentsOf: root.appendingPathComponent("Ventilador.icon/Assets/fan_halftone.png")))
        let original = try XCTUnwrap(source.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(original.width, 949)
        XCTAssertEqual(original.height, 949)
        // Bounds of the original artwork's nontransparent pixels.
        let cropped = try XCTUnwrap(original.cropping(to: CGRect(x: 63, y: 66, width: 803, height: 772)))
        let artwork = NSImage(cgImage: cropped, size: NSSize(width: 803, height: 772))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixelSide, pixelsHigh: pixelSide,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = NSSize(width: 16, height: 16)
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        let height = 16.0 * 772.0 / 803.0
        artwork.draw(in: NSRect(x: 0, y: (16 - height) / 2, width: 16, height: height),
                     from: .zero, operation: .sourceOver, fraction: 1)
        return bitmap
    }

}
