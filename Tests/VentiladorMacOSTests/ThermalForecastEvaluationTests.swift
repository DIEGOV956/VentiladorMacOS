import Foundation
import XCTest
@testable import VentiladorMacOS

final class ThermalForecastEvaluationTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testForecastIsFrozenAndOnlyOneWindowCanBePending() throws {
        var tracker = ThermalEvaluationTracker()
        let forecast = forecast()
        let pending = try XCTUnwrap(tracker.issue(forecast))
        XCTAssertEqual(pending.forecast, forecast)
        XCTAssertTrue(pending.isValid)
        XCTAssertNil(tracker.issue(self.forecast(at: start.addingTimeInterval(30))))
        for second in stride(from: 30, through: 300, by: 30) {
            let result = tracker.observe(
                temperature: second == 150 ? 90 : 60,
                isOnBattery: false, at: start.addingTimeInterval(Double(second)))
            if second == 300 {
                let completed = try XCTUnwrap(result)
                XCTAssertEqual(completed.status, .completed)
                XCTAssertEqual(completed.forecast, forecast)
                XCTAssertEqual(completed.observedPeak, 90)
                XCTAssertEqual(completed.coverage, 1)
                XCTAssertTrue(completed.isValid)
            } else {
                XCTAssertNil(result)
            }
        }
        XCTAssertFalse(tracker.isAwaitingOutcome)
    }

    func testObservationAfterDeadlineClosesButCannotSupplyThePeak() throws {
        var tracker = ThermalEvaluationTracker()
        _ = tracker.issue(forecast())
        for second in stride(from: 30, through: 270, by: 30) {
            XCTAssertNil(
                tracker.observe(
                    temperature: 70, isOnBattery: false,
                    at: start.addingTimeInterval(Double(second))))
        }
        XCTAssertNil(tracker.observe(temperature: 82, isOnBattery: false, at: start.addingTimeInterval(290)))
        let result = try XCTUnwrap(
            tracker.observe(
                temperature: 114, isOnBattery: false,
                at: start.addingTimeInterval(310)))
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(result.observedPeak, 82)
        XCTAssertEqual(result.observedThrough, start.addingTimeInterval(290))
        XCTAssertEqual(result.coverage, 290.0 / 300, accuracy: 1e-12)
        XCTAssertTrue(result.isValid)
    }

    func testGapAboveSixtySecondsIsDiscardedRatherThanInterpolated() throws {
        var tracker = ThermalEvaluationTracker()
        _ = tracker.issue(forecast())
        XCTAssertNil(tracker.observe(temperature: 75, isOnBattery: false, at: start.addingTimeInterval(60)))
        let result = try XCTUnwrap(
            tracker.observe(
                temperature: 95, isOnBattery: false,
                at: start.addingTimeInterval(121)))
        XCTAssertEqual(result.status, .discarded)
        XCTAssertEqual(result.discardReason, .observationGap)
        XCTAssertNil(result.observedPeak)
        XCTAssertTrue(result.isValid)
    }

    func testClockReversalAndInvalidTelemetryDoNotAcquireEvaluationSamples() throws {
        for (date, temperature, reason) in [
            (start.addingTimeInterval(-1), 70.0, ThermalEvaluationDiscardReason.clockReversal),
            (start.addingTimeInterval(30), Double.nan, .invalidTelemetry),
            (Date(timeIntervalSince1970: .infinity), 70, .invalidTelemetry),
        ] {
            var tracker = ThermalEvaluationTracker()
            _ = tracker.issue(forecast())
            let result = try XCTUnwrap(tracker.observe(temperature: temperature, isOnBattery: false, at: date))
            XCTAssertEqual(result.discardReason, reason)
            XCTAssertEqual(result.status, .discarded)
            XCTAssertTrue(result.isValid)
            XCTAssertNil(tracker.observe(temperature: 90, isOnBattery: false, at: start.addingTimeInterval(300)))
        }
    }

    func testPowerSourceChangeDoesNotMixBatteryAndExternalPowerOutcomes() throws {
        var tracker = ThermalEvaluationTracker()
        _ = tracker.issue(forecast(onBattery: true))
        let result = try XCTUnwrap(
            tracker.observe(
                temperature: 70, isOnBattery: false,
                at: start.addingTimeInterval(30)))
        XCTAssertEqual(result.discardReason, .powerSourceChanged)
        XCTAssertNil(result.observedPeak)
    }

    func testIncompleteFinalCoverageCannotBeScored() throws {
        var tracker = ThermalEvaluationTracker()
        _ = tracker.issue(forecast())
        for second in stride(from: 30, through: 240, by: 30) {
            _ = tracker.observe(temperature: 70, isOnBattery: false, at: start.addingTimeInterval(Double(second)))
        }
        _ = tracker.observe(temperature: 80, isOnBattery: false, at: start.addingTimeInterval(260))
        let result = try XCTUnwrap(
            tracker.observe(
                temperature: 100, isOnBattery: false,
                at: start.addingTimeInterval(305)))
        XCTAssertEqual(result.status, .discarded)
        XCTAssertEqual(result.discardReason, .insufficientCoverage)
        XCTAssertEqual(result.coverage, 260.0 / 300, accuracy: 1e-12)
        XCTAssertNil(result.observedPeak)
    }

    func testLifecycleDiscardDoesNotInventAnOutcomeOrReplayIt() throws {
        var tracker = ThermalEvaluationTracker()
        _ = tracker.issue(forecast())
        _ = tracker.observe(temperature: 80, isOnBattery: false, at: start.addingTimeInterval(30))
        let result = try XCTUnwrap(tracker.discard(reason: .lifecycle, at: start.addingTimeInterval(35)))
        XCTAssertEqual(result.status, .discarded)
        XCTAssertNil(result.observedPeak)
        XCTAssertEqual(result.observedThrough, start.addingTimeInterval(30))
        XCTAssertNil(tracker.discard(reason: .lifecycle, at: start.addingTimeInterval(40)))
    }

    func testMalformedFeatureVectorsAndModelIdentityAreRejected() throws {
        let base = try JSONEncoder().encode(forecast())
        for replacement in [
            ("neuralFeatures", [0.5] as Any),
            ("regressionFeatures", [Double](repeating: 0.2, count: 8) as Any),
            ("neuralModelIdentity", "not-a-model-digest" as Any),
            ("horizon", 299 as Any),
        ] {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: base) as? [String: Any])
            object[replacement.0] = replacement.1
            let invalid = try JSONDecoder().decode(
                ThermalEvaluationForecast.self,
                from: JSONSerialization.data(withJSONObject: object))
            XCTAssertFalse(invalid.isValid)
            var tracker = ThermalEvaluationTracker()
            XCTAssertNil(tracker.issue(invalid))
        }
    }

    func testMetricsCompareFrozenPredictionsWithOutcomesAndSplitPowerSources() throws {
        let battery = completed(forecast(onBattery: true, neural: 95, combined: 80), observed: 90)
        let external = completed(forecast(at: start.addingTimeInterval(600), neural: 65, combined: 90), observed: 70)
        let snapshot = ThermalEvaluationSnapshot(records: [battery, external], now: start.addingTimeInterval(1_000))
        let combined = snapshot.last24Hours.overall.combined
        XCTAssertEqual(combined.sampleCount, 2)
        XCTAssertEqual(try XCTUnwrap(combined.meanAbsoluteErrorCelsius), 15)
        XCTAssertEqual(try XCTUnwrap(combined.rootMeanSquaredErrorCelsius), sqrt(250), accuracy: 1e-12)
        XCTAssertEqual(combined.signedBiasCelsius, 5)
        XCTAssertEqual(snapshot.last24Hours.overall.neural.meanAbsoluteErrorCelsius, 5)
        XCTAssertEqual(snapshot.last24Hours.overall.neural.signedBiasCelsius, 0)
        XCTAssertEqual(snapshot.last24Hours.onBattery.combined.sampleCount, 1)
        XCTAssertEqual(snapshot.last24Hours.onExternalPower.combined.sampleCount, 1)
        XCTAssertEqual(snapshot.last24Hours.overall.currentTemperatureBaseline.meanAbsoluteErrorCelsius, 30)
    }

    func testCombinedBaselineUsesTheExactSameForecastCohort() {
        let combined = completed(forecast(combined: 80), observed: 60)
        let neuralOnly = completed(forecast(at: start.addingTimeInterval(600), combined: nil), observed: 110)
        let snapshot = ThermalEvaluationSnapshot(records: [combined, neuralOnly], now: start.addingTimeInterval(1_000))
        let metrics = snapshot.last7Days.overall

        XCTAssertEqual(metrics.combined.sampleCount, 1)
        XCTAssertEqual(metrics.combinedCurrentTemperatureBaseline.sampleCount, metrics.combined.sampleCount)
        XCTAssertEqual(metrics.combinedCurrentTemperatureBaseline.meanAbsoluteErrorCelsius, 10)
        XCTAssertEqual(metrics.currentTemperatureBaseline.sampleCount, metrics.neural.sampleCount)
        XCTAssertEqual(metrics.currentTemperatureBaseline.meanAbsoluteErrorCelsius, 35)
    }

    func testCombinedBaselineKeepsTheSameCohortWithinTimeAndPowerFilters() {
        let now = start.addingTimeInterval(3 * 24 * 60 * 60)
        let recent = now.addingTimeInterval(-600)
        let old = now.addingTimeInterval(-2 * 24 * 60 * 60)
        let records = [
            completed(forecast(at: recent, onBattery: true), observed: 80),
            completed(forecast(at: recent, combined: nil), observed: 100),
            completed(forecast(at: old), observed: 60),
        ]
        let snapshot = ThermalEvaluationSnapshot(records: records, now: now)

        for window in [snapshot.last24Hours, snapshot.last7Days] {
            for metrics in [window.overall, window.onBattery, window.onExternalPower] {
                XCTAssertEqual(metrics.combinedCurrentTemperatureBaseline.sampleCount, metrics.combined.sampleCount)
            }
        }
        XCTAssertEqual(snapshot.last24Hours.overall.combinedCurrentTemperatureBaseline.meanAbsoluteErrorCelsius, 30)
        XCTAssertEqual(snapshot.last24Hours.onExternalPower.combinedCurrentTemperatureBaseline, .empty)
        XCTAssertEqual(snapshot.last7Days.overall.combinedCurrentTemperatureBaseline.meanAbsoluteErrorCelsius, 20)
        XCTAssertEqual(
            snapshot.last7Days.onExternalPower.combinedCurrentTemperatureBaseline.meanAbsoluteErrorCelsius, 10)
    }

    func testPairedBaselineIsAdditiveAndOldExportsDoNotInventAPairedCohort() throws {
        let record = completed(forecast(), observed: 90)
        let metrics = ThermalEvaluationSnapshot(records: [record], now: start.addingTimeInterval(1_000))
            .last7Days.overall
        let data = try JSONEncoder().encode(metrics)
        let decoded = try JSONDecoder().decode(ThermalEvaluationModelMetrics.self, from: data)
        XCTAssertEqual(decoded, metrics)

        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(old.removeValue(forKey: "combinedCurrentTemperatureBaseline"))
        let legacy = try JSONDecoder().decode(
            ThermalEvaluationModelMetrics.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(legacy.combined, metrics.combined)
        XCTAssertEqual(legacy.neural, metrics.neural)
        XCTAssertEqual(legacy.currentTemperatureBaseline, metrics.currentTemperatureBaseline)
        XCTAssertEqual(legacy.combinedCurrentTemperatureBaseline, .empty)
    }

    func testPendingDiscardedAndUnprofiledPredictionsHaveSeparateDenominators() throws {
        var tracker = ThermalEvaluationTracker()
        let pending = try XCTUnwrap(tracker.issue(forecast()))
        let discarded = pending.discarded(reason: .lifecycle, at: start.addingTimeInterval(20))
        let neuralOnly = completed(forecast(at: start.addingTimeInterval(600), combined: nil), observed: 80)
        let snapshot = ThermalEvaluationSnapshot(
            records: [discarded, neuralOnly], now: start.addingTimeInterval(1_000))
        XCTAssertEqual(snapshot.last7Days.emittedCount, 2)
        XCTAssertEqual(snapshot.last7Days.discardedCount, 1)
        XCTAssertEqual(snapshot.last7Days.overall.neural.sampleCount, 1)
        XCTAssertEqual(snapshot.last7Days.overall.combined.sampleCount, 0)
    }

    func testMetricsRejectFutureAndExpiredEvidenceAndSeparateTimeWindows() {
        let now = start.addingTimeInterval(10 * 24 * 60 * 60)
        let dayOld = completed(forecast(at: now.addingTimeInterval(-2 * 24 * 60 * 60)), observed: 80)
        let expired = completed(forecast(at: now.addingTimeInterval(-8 * 24 * 60 * 60)), observed: 80)
        let future = completed(forecast(at: now.addingTimeInterval(1)), observed: 80)
        let notYetObserved = completed(forecast(at: now.addingTimeInterval(-200)), observed: 80)
        let snapshot = ThermalEvaluationSnapshot(records: [dayOld, expired, future, notYetObserved], now: now)
        XCTAssertEqual(snapshot.last24Hours.emittedCount, 0)
        XCTAssertEqual(snapshot.last7Days.emittedCount, 1)
    }

    func testSwiftDataKeepsFinalOutcomesImmutableAndRejectsConflictingForecasts() async throws {
        let store = try ThermalEvaluationStore.make(inMemory: true)
        let f = forecast()
        var tracker = ThermalEvaluationTracker()
        let pending = try XCTUnwrap(tracker.issue(f))
        let final = completed(f, observed: 85)
        let now = start.addingTimeInterval(301)
        try await store.upsert([pending, final, pending], now: now)
        let records = try await store.records(now: now)
        XCTAssertEqual(records, [final])
        let conflicting = completed(forecast(id: f.id, neural: 99), observed: 85)
        do {
            try await store.upsert([conflicting], now: now)
            XCTFail("The same ID cannot identify a different forecast")
        } catch ThermalEvaluationStore.StoreError.conflictingForecast {
            // Expected: the original forecast and its final outcome survive.
        }
        let surviving = try await store.records(now: now)
        XCTAssertEqual(surviving, [final])
    }

    func testSwiftDataRestartDiscardsPendingRecordsWithoutScoringThem() async throws {
        let store = try ThermalEvaluationStore.make(inMemory: true)
        var tracker = ThermalEvaluationTracker()
        let pending = try XCTUnwrap(tracker.issue(forecast()))
        try await store.upsert([pending], now: start)
        let records = try await store.recoverInterruptedRecords(now: start.addingTimeInterval(20))
        XCTAssertEqual(records.first?.status, .discarded)
        XCTAssertEqual(records.first?.discardReason, .restarted)
        let snapshot = ThermalEvaluationSnapshot(records: records, now: start.addingTimeInterval(20))
        XCTAssertEqual(snapshot.last24Hours.emittedCount, 1)
        XCTAssertEqual(snapshot.last24Hours.overall.neural.sampleCount, 0)
    }

    func testSwiftDataEnforcesRetentionAndCountBoundWithoutChangingPeaks() async throws {
        let store = try ThermalEvaluationStore.make(inMemory: true)
        let now = start.addingTimeInterval(10 * 24 * 60 * 60)
        let records = (0..<5).map { index in
            completed(forecast(at: now.addingTimeInterval(Double(index - 10) * 600)), observed: Double(80 + index))
        }
        let old = completed(forecast(at: now.addingTimeInterval(-8 * 24 * 60 * 60)), observed: 110)
        try await store.upsert([old] + records, now: now, maximumRecords: 2)
        let retained = try await store.records(now: now)
        XCTAssertEqual(retained.map(\.id), Array(records.suffix(2)).map(\.id))
        XCTAssertEqual(retained.map(\.observedPeak), [83, 84])
    }

    @MainActor
    func testResetWhileInitialStoreLoadIsPendingCannotResurrectDeletedEvaluation() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let stored = completed(forecast(at: now.addingTimeInterval(-400)), observed: 85)
        let initialStore = try ThermalEvaluationStore.make(url: fixture.url)
        try await initialStore.upsert([stored], now: now)
        let service = ThermalEvaluationService(storageDirectory: fixture.directory, persistenceEnabled: true)
        service.reset(now: now)
        await service.refresh(now: now)
        XCTAssertEqual(service.snapshot.last7Days.emittedCount, 0)
        let persisted = try await initialStore.records(now: now)
        XCTAssertTrue(persisted.isEmpty)
    }

    @MainActor
    func testSnapshotObserverResetCannotResurrectTheErasedForecast() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let service = ThermalEvaluationService(storageDirectory: fixture.directory, persistenceEnabled: true)
        await service.refresh(now: now)

        var didReset = false
        service.onSnapshot = { snapshot in
            guard !didReset, snapshot.last7Days.pendingCount == 1 else { return }
            didReset = true
            service.reset(now: now)
        }
        defer { service.onSnapshot = nil }
        service.issue(forecast(at: now))
        await service.refresh(now: now)

        XCTAssertTrue(didReset)
        XCTAssertEqual(service.snapshot.last7Days.emittedCount, 0)
        let store = try ThermalEvaluationStore.make(url: fixture.url)
        let persisted = try await store.records(now: now)
        XCTAssertTrue(persisted.isEmpty)
    }

    @MainActor
    func testForecastIssuedByResetObserverPersistsAfterTheClear() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let service = ThermalEvaluationService(storageDirectory: fixture.directory, persistenceEnabled: true)
        service.issue(forecast(at: now))
        await service.refresh(now: now)
        XCTAssertEqual(service.snapshot.last7Days.pendingCount, 1)

        let resetAt = now.addingTimeInterval(1)
        let replacement = forecast(at: resetAt)
        var didIssue = false
        service.onSnapshot = { snapshot in
            guard !didIssue, snapshot.last7Days.emittedCount == 0 else { return }
            didIssue = true
            service.issue(replacement)
        }
        defer { service.onSnapshot = nil }
        service.reset(now: resetAt)
        await service.refresh(now: resetAt)

        XCTAssertTrue(didIssue)
        let store = try ThermalEvaluationStore.make(url: fixture.url)
        let persisted = try await store.records(now: resetAt)
        XCTAssertEqual(persisted.map(\.id), [replacement.id])
    }

    @MainActor
    func testDurableServiceExportPreservesCompleteInputsAndPrivateStorePermissions() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let service = ThermalEvaluationService(storageDirectory: fixture.directory, persistenceEnabled: true)
        let issued = forecast(at: now)
        service.issue(issued)
        for second in stride(from: 30, through: 300, by: 30) {
            service.observe(
                temperature: second == 150 ? 90 : 60,
                isOnBattery: false, now: now.addingTimeInterval(Double(second)))
        }
        let data = try await service.exportJSON(now: now.addingTimeInterval(300))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let exported = try decoder.decode(ThermalEvaluationExport.self, from: data)
        XCTAssertEqual(exported.schemaVersion, 1)
        XCTAssertEqual(exported.records.count, 1)
        XCTAssertEqual(exported.records.first?.forecast, issued)
        XCTAssertEqual(exported.records.first?.observedPeak, 90)
        for suffix in ["", "-wal", "-shm"] {
            let path = fixture.url.path + suffix
            if FileManager.default.fileExists(atPath: path) {
                let attributes = try FileManager.default.attributesOfItem(atPath: path)
                XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
            }
        }
    }

    @MainActor
    func testEngineScoresAnEmittedForecastWithoutReplacingItWithTrainingOutcome() async throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        sample(engine, at: now, temperature: 60)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let first = try decoder.decode(
            ThermalEvaluationExport.self,
            from: await engine.exportEvaluationJSON(now: now))
        let issued = try XCTUnwrap(first.records.first?.forecast)
        XCTAssertEqual(issued.neuralTrainingSampleCount, 0)
        XCTAssertNil(issued.combinedPredictedPeak)
        for second in stride(from: 30, through: 300, by: 30) {
            sample(engine, at: now.addingTimeInterval(Double(second)), temperature: second == 150 ? 90 : 60)
        }
        let final = try decoder.decode(
            ThermalEvaluationExport.self,
            from: await engine.exportEvaluationJSON(now: now.addingTimeInterval(300)))
        let outcome = try XCTUnwrap(final.records.first { $0.id == issued.id })
        XCTAssertEqual(outcome.forecast, issued)
        XCTAssertEqual(outcome.status, .completed)
        XCTAssertEqual(outcome.observedPeak, 90)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 1)
        XCTAssertEqual(engine.evaluationSnapshot.last24Hours.overall.neural.sampleCount, 1)
        XCTAssertEqual(engine.evaluationSnapshot.last24Hours.overall.combined.sampleCount, 0)
    }

    @MainActor
    func testMissingCriticalSignalsCannotIssueAProspectiveForecast() async throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        let now = Date()
        engine.update(
            activeBundleIDs: ["test.evaluation"], appNames: [:], currentTemp: 92,
            currentRPM: 3_000, minRPM: 2_000, maxRPM: 6_000, isOnBattery: false,
            isControllerActive: false, cpuTemperature: 60, gpuTemperature: nil,
            now: now, cpuUsageOverride: 0.2)
        await engine.refreshEvaluation(now: now)
        XCTAssertEqual(engine.evaluationSnapshot.last7Days.emittedCount, 0)
    }

    @MainActor
    func testEngineEvaluatesHotOrRapidWarmingWithoutADetectedApp() async throws {
        let cases: [(Double, Double, ThermalEvaluationCaptureReason?)] = [
            (69, 0.08, nil), (75, .infinity, nil), (75, 0.02, nil),
            (75, 0.06, .rapidWarming), (85, 0, .highTemperature),
        ]
        let now = Date()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        for (temperature, slope, reason) in cases {
            let engine = AdaptiveLearningEngine(persistenceEnabled: false)
            engine.update(
                activeBundleIDs: [], appNames: [:], currentTemp: temperature,
                currentRPM: 3_000, minRPM: 2_000, maxRPM: 6_000, isOnBattery: false,
                isControllerActive: false, cpuTemperature: 63, gpuTemperature: 50,
                thermalSlopePerSecond: slope, now: now, cpuUsageOverride: 0.2)
            let snapshot = try decoder.decode(
                ThermalEvaluationExport.self, from: await engine.exportEvaluationJSON(now: now))
            XCTAssertEqual(snapshot.records.count, reason == nil ? 0 : 1)
            if let reason {
                let issued = try XCTUnwrap(snapshot.records.first?.forecast)
                XCTAssertEqual(issued.captureReason, reason)
                XCTAssertGreaterThanOrEqual(issued.neuralPredictedPeak, temperature)
                XCTAssertGreaterThanOrEqual(issued.displayedNeuralPeak, temperature)
                XCTAssertNil(issued.combinedPredictedPeak)
            }
            XCTAssertEqual(engine.modelSampleCount, 0)
        }
    }

    func testLegacyBelowInitialForecastRemainsDecodableAndNewForecastsRequireTheFloor() throws {
        var legacy = forecast(neural: 49)
        let encoded = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(ThermalEvaluationForecast.self, from: encoded)
        XCTAssertNil(decoded.captureReason)
        XCTAssertTrue(decoded.isValid)

        legacy.captureReason = .activeWorkload
        XCTAssertFalse(legacy.isValid)
    }

    private func forecast(
        id: UUID = UUID(), at date: Date? = nil, onBattery: Bool = false,
        neural: Double = 70, combined: Double? = 80
    ) -> ThermalEvaluationForecast {
        ThermalEvaluationForecast(
            id: id, issuedAt: date ?? start, horizon: 300,
            initialTemperature: 50, isOnBattery: onBattery, workloadCategory: "Test",
            neuralFeatures: Array(repeating: 0.5, count: 10),
            regressionFeatures: combined == nil ? nil : Array(repeating: 0.5, count: 9),
            neuralPredictedPeak: neural, displayedNeuralPeak: neural,
            combinedPredictedPeak: combined, combinedProfileID: combined == nil ? nil : "test.application",
            neuralModelIdentity: String(repeating: "a", count: 64), neuralTrainingSampleCount: 25,
            regressionTrainingSampleCount: 24, appVersion: "test")
    }

    private func completed(_ forecast: ThermalEvaluationForecast, observed: Double) -> ThermalEvaluationRecord {
        ThermalEvaluationRecord(
            schemaVersion: 1, forecast: forecast, status: .completed,
            closedAt: forecast.targetAt, observedThrough: forecast.targetAt, observedPeak: observed,
            observedSampleCount: 11, coverage: 1, discardReason: nil)
    }

    @MainActor
    private func sample(_ engine: AdaptiveLearningEngine, at date: Date, temperature: Double) {
        engine.update(
            activeBundleIDs: ["test.evaluation"], appNames: [:], currentTemp: temperature,
            currentRPM: 3_000, minRPM: 2_000, maxRPM: 6_000, isOnBattery: false,
            isControllerActive: false, cpuTemperature: temperature, gpuTemperature: 50,
            now: date, cpuUsageOverride: 0.2)
    }

    private struct Fixture {
        let directory: URL
        var url: URL { directory.appendingPathComponent("forecast_evaluation.store") }
        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        func remove() { try? FileManager.default.removeItem(at: directory) }
    }
}
