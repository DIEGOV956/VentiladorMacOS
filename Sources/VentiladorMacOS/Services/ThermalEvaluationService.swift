import Foundation

/// Sampling and publication are synchronous with the engine; SQLite work runs
/// on a separate model actor, in an ordered queue, outside the control path.
@MainActor
final class ThermalEvaluationService {
    private(set) var snapshot: ThermalEvaluationSnapshot = .empty
    var onSnapshot: (@MainActor (ThermalEvaluationSnapshot) -> Void)?

    private var tracker = ThermalEvaluationTracker()
    private var cache: [UUID: ThermalEvaluationRecord] = [:]
    private var store: ThermalEvaluationStore?
    private var operation: Task<Void, Never>?
    private var generation = 0
    private var storageIssue: String?
    private let storageURL: URL?

    var needsForecast: Bool { !tracker.isAwaitingOutcome }

    init(storageDirectory: URL?, persistenceEnabled: Bool) {
        storageURL =
            persistenceEnabled
            ? (storageDirectory
                ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("VentiladorMacOS", isDirectory: true))
                .appendingPathComponent("forecast_evaluation.store")
            : nil
        if storageURL != nil { enqueue(records: [], now: Date()) }
    }

    func observe(temperature: Double, isOnBattery: Bool, now: Date) {
        if let record = tracker.observe(temperature: temperature, isOnBattery: isOnBattery, at: now) {
            accept(record, now: now)
        }
    }

    func issue(_ forecast: ThermalEvaluationForecast) {
        if let record = tracker.issue(forecast) { accept(record, now: forecast.issuedAt) }
    }

    func discard(reason: ThermalEvaluationDiscardReason, now: Date = Date()) {
        if let record = tracker.discard(reason: reason, at: now) { accept(record, now: now) }
    }

    func reset(now: Date = Date()) {
        generation += 1
        tracker = ThermalEvaluationTracker()
        cache.removeAll()
        defer { publish(now: now) }
        guard storageURL != nil else { return }
        let previous = operation
        let revision = generation
        operation = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.generation == revision else { return }
            let issue: String?
            do {
                let store = try await self.openStore(now: now, revision: revision, recovering: false)
                guard self.generation == revision else { return }
                try await store.clear()
                issue = nil
            } catch {
                issue = "No se pudo guardar la evaluación local."
            }
            guard self.generation == revision else { return }
            self.storageIssue = issue
            self.publish(now: now)
        }
    }

    func refresh(now: Date = Date()) async {
        guard storageURL != nil else {
            publish(now: now)
            return
        }
        let previous = operation
        let revision = generation
        let refresh = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.generation == revision else { return }
            if let store = self.store {
                let records = try? await store.records(now: now)
                guard self.generation == revision else { return }
                if let records {
                    self.merge(records)
                    self.storageIssue = nil
                } else {
                    self.storageIssue = "No se pudo abrir la evaluación local."
                }
            }
            self.publish(now: now)
        }
        operation = refresh
        await refresh.value
    }

    func exportJSON(now: Date = Date()) async throws -> Data {
        await refresh(now: now)
        let records = retainedRecords(now: now)
        let payload = ThermalEvaluationExport(
            schemaVersion: 1, timestampEncoding: "secondsSince1970",
            exportedAt: now, snapshot: snapshot, records: records)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Numeric seconds preserve subsecond sensor timestamps. ISO8601's
        // default whole-second encoder would invalidate sampled coverage.
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(payload)
    }

    private func accept(_ record: ThermalEvaluationRecord, now: Date) {
        cache[record.id] = record
        // Snapshot subscribers can synchronously reset or issue another forecast.
        // Preserve that same ordering in the storage queue before notifying them.
        enqueue(records: [record], now: now)
        publish(now: now)
    }

    private func enqueue(records: [ThermalEvaluationRecord], now: Date) {
        guard storageURL != nil else { return }
        let previous = operation
        let revision = generation
        operation = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.generation == revision else { return }
            let issue: String?
            do {
                let store = try await self.openStore(now: now, revision: revision)
                guard self.generation == revision else { return }
                try await store.upsert(records, now: now)
                issue = nil
            } catch {
                issue = "No se pudo guardar la evaluación local."
            }
            guard self.generation == revision else { return }
            self.storageIssue = issue
            self.publish(now: now)
        }
    }

    private func openStore(now: Date, revision: Int, recovering: Bool = true) async throws -> ThermalEvaluationStore {
        if let store { return store }
        guard let storageURL else { throw CocoaError(.fileNoSuchFile) }
        let created = try await Task.detached(priority: .utility) {
            try ThermalEvaluationStore.make(url: storageURL)
        }.value
        store = created
        if recovering {
            let recovered = try await created.recoverInterruptedRecords(now: now)
            if generation == revision { merge(recovered) }
        }
        return created
    }

    private func merge(_ records: [ThermalEvaluationRecord]) {
        for record in records where record.isValid {
            // Startup may complete after live observations have started. Keep
            // the live revision instead of replacing it with an older disk row.
            if cache[record.id] == nil { cache[record.id] = record }
        }
    }

    private func retainedRecords(now: Date) -> [ThermalEvaluationRecord] {
        let cutoff = now.addingTimeInterval(-ThermalEvaluationPolicy.retention)
        return Array(
            cache.values.filter { $0.forecast.issuedAt >= cutoff }
                .sorted { $0.forecast.issuedAt > $1.forecast.issuedAt }
                .prefix(ThermalEvaluationPolicy.maximumRecords)
        ).reversed()
    }

    private func publish(now: Date) {
        guard ThermalEvaluationPolicy.validDate(now) else { return }
        let retained = retainedRecords(now: now)
        cache = Dictionary(uniqueKeysWithValues: retained.map { ($0.id, $0) })
        snapshot = ThermalEvaluationSnapshot(records: retained, now: now, storageIssue: storageIssue)
        onSnapshot?(snapshot)
    }
}
