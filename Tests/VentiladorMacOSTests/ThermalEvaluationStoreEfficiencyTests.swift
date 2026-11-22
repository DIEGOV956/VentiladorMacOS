import Foundation
import SwiftData
import XCTest
@testable import VentiladorMacOS

final class ThermalEvaluationStoreEfficiencyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testRestartOnlySavesTheInterruptedForecastAndKeepsAllFinalOutcomes() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try ThermalEvaluationStore.make(url: fixture.url)
        let completed = (1...24).map { index in
            record(at: now.addingTimeInterval(Double(-index) * 600), completed: true)
        }
        let pending = record(at: now.addingTimeInterval(-20), completed: false)
        try await store.upsert(completed + [pending], now: now)
        let before = try await store.historyChangeCount()
        XCTAssertGreaterThanOrEqual(before, 25, "The persistent store must expose real saved changes")

        let recovered = try await store.recoverInterruptedRecords(now: now)
        let after = try await store.historyChangeCount()
        XCTAssertEqual(after - before, 1, "Only pending-to-restarted recovery should create a saved change")
        XCTAssertEqual(recovered.count, 25)
        for final in completed { XCTAssertEqual(recovered.first { $0.id == final.id }, final) }
        let interrupted = try XCTUnwrap(recovered.first { $0.id == pending.id })
        XCTAssertEqual(interrupted.status, .discarded)
        XCTAssertEqual(interrupted.discardReason, .restarted)
        XCTAssertNil(interrupted.observedPeak)

        let second = try await store.recoverInterruptedRecords(now: now)
        let afterSecond = try await store.historyChangeCount()
        XCTAssertEqual(second, recovered)
        XCTAssertEqual(afterSecond, after, "A second restart with no pending forecast must perform no saved changes")
    }

    func testIdenticalUpsertDoesNotRewritePendingOrFinalRecords() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try ThermalEvaluationStore.make(url: fixture.url)
        let records = [
            record(at: now.addingTimeInterval(-600), completed: true),
            record(at: now.addingTimeInterval(-20), completed: false),
        ]
        try await store.upsert(records, now: now)
        let before = try await store.historyChangeCount()
        XCTAssertGreaterThanOrEqual(before, 2)
        try await store.upsert(records, now: now)
        let after = try await store.historyChangeCount()
        XCTAssertEqual(after, before)
        let persisted = try await store.records(now: now)
        XCTAssertEqual(persisted, records)
    }

    private func record(at date: Date, completed: Bool) -> ThermalEvaluationRecord {
        let forecast = ThermalEvaluationForecast(
            id: UUID(), issuedAt: date, horizon: 300,
            initialTemperature: 50, isOnBattery: false, workloadCategory: "Test",
            neuralFeatures: Array(repeating: 0.5, count: 10),
            regressionFeatures: Array(repeating: 0.5, count: 9),
            neuralPredictedPeak: 70, displayedNeuralPeak: 70,
            combinedPredictedPeak: 75, combinedProfileID: "test.application",
            neuralModelIdentity: String(repeating: "a", count: 64), neuralTrainingSampleCount: 25,
            regressionTrainingSampleCount: 24, appVersion: "test")
        return ThermalEvaluationRecord(
            schemaVersion: 1, forecast: forecast, status: completed ? .completed : .pending,
            closedAt: completed ? forecast.targetAt : nil,
            observedThrough: completed ? forecast.targetAt : date,
            observedPeak: completed ? 80 : nil, observedSampleCount: completed ? 11 : 1,
            coverage: completed ? 1 : 0, discardReason: nil)
    }

    private struct Fixture {
        let directory: URL
        var url: URL { directory.appendingPathComponent("evaluation.store") }
        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        func remove() { try? FileManager.default.removeItem(at: directory) }
    }
}

private extension ThermalEvaluationStore {
    /// Observe actual SwiftData history in a disposable store, rather than
    /// adding counters or a test-only branch to the production write path.
    func historyChangeCount() throws -> Int {
        try modelContext.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>())
            .reduce(0) { $0 + $1.changes.count }
    }
}
