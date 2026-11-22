import Foundation
import SwiftData

enum ThermalEvaluationSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [Forecast.self] }

    @Model
    final class Forecast {
        @Attribute(.unique) var id: UUID
        var issuedAt: Date
        var payload: Data

        init(record: ThermalEvaluationRecord, payload: Data) {
            id = record.id
            issuedAt = record.forecast.issuedAt
            self.payload = payload
        }
    }
}

enum ThermalEvaluationMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [ThermalEvaluationSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

/// SwiftData instances and contexts never leave this model actor. The engine
/// exchanges immutable, validated values rather than managed model objects.
@ModelActor
actor ThermalEvaluationStore {
    enum StoreError: Error { case invalidRecord, oversizedPayload, conflictingForecast }
    private typealias Stored = ThermalEvaluationSchemaV1.Forecast

    nonisolated static func make(url: URL? = nil, inMemory: Bool = false) throws -> ThermalEvaluationStore {
        let schema = Schema(versionedSchema: ThermalEvaluationSchemaV1.self)
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(
                "ThermalEvaluation", schema: schema,
                isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        } else {
            guard let url else { throw CocoaError(.fileNoSuchFile) }
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: url.deletingLastPathComponent().path)
            configuration = ModelConfiguration(
                "ThermalEvaluation", schema: schema, url: url,
                cloudKitDatabase: .none)
        }
        let container = try ModelContainer(
            for: schema, migrationPlan: ThermalEvaluationMigrationPlan.self,
            configurations: [configuration])
        return ThermalEvaluationStore(modelContainer: container)
    }

    func upsert(
        _ records: [ThermalEvaluationRecord], now: Date,
        maximumRecords: Int = ThermalEvaluationPolicy.maximumRecords
    ) throws {
        modelContext.autosaveEnabled = false
        do {
            for record in records {
                guard record.isValid else { throw StoreError.invalidRecord }
                let payload = try JSONEncoder().encode(record)
                guard payload.count <= ThermalEvaluationPolicy.maximumPayloadBytes else {
                    throw StoreError.oversizedPayload
                }
                let identifier = record.id
                var descriptor = FetchDescriptor<Stored>(predicate: #Predicate { $0.id == identifier })
                descriptor.fetchLimit = 1
                if let existing = try modelContext.fetch(descriptor).first {
                    let previous = try decode(existing)
                    guard previous.forecast == record.forecast else { throw StoreError.conflictingForecast }
                    // A final result is immutable. An old asynchronous pending
                    // write cannot turn a completed or discarded result back.
                    if previous.status == .pending && previous != record { existing.payload = payload }
                } else {
                    modelContext.insert(Stored(record: record, payload: payload))
                }
            }
            if modelContext.hasChanges { try modelContext.save() }
            try prune(now: now, maximumRecords: maximumRecords)
            protectFiles()
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    func records(now: Date) throws -> [ThermalEvaluationRecord] {
        try prune(now: now)
        var descriptor = FetchDescriptor<Stored>(sortBy: [SortDescriptor(\.issuedAt, order: .reverse)])
        descriptor.fetchLimit = ThermalEvaluationPolicy.maximumRecords
        return try modelContext.fetch(descriptor).compactMap { try? decode($0) }.reversed()
    }

    /// A process restart has no continuous sensor observations for a saved
    /// pending forecast. Preserve its emission for the denominator, never score it.
    func recoverInterruptedRecords(now: Date) throws -> [ThermalEvaluationRecord] {
        var interrupted: [ThermalEvaluationRecord] = []
        let recovered = try records(now: now).map { record in
            guard record.status == .pending else { return record }
            let discarded = record.discarded(reason: .restarted, at: now)
            interrupted.append(discarded)
            return discarded
        }
        // Final outcomes are immutable. Reopening the app must not fetch,
        // re-encode and rewrite every retained outcome merely to recover the
        // usually single interrupted forecast.
        if !interrupted.isEmpty { try upsert(interrupted, now: now) }
        return recovered
    }

    func clear() throws {
        modelContext.autosaveEnabled = false
        do {
            try modelContext.delete(model: Stored.self)
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    private func decode(_ stored: Stored) throws -> ThermalEvaluationRecord {
        guard stored.payload.count <= ThermalEvaluationPolicy.maximumPayloadBytes else {
            throw StoreError.oversizedPayload
        }
        let record = try JSONDecoder().decode(ThermalEvaluationRecord.self, from: stored.payload)
        guard record.isValid, record.id == stored.id, record.forecast.issuedAt == stored.issuedAt else {
            throw StoreError.invalidRecord
        }
        return record
    }

    private func prune(now: Date, maximumRecords: Int = ThermalEvaluationPolicy.maximumRecords) throws {
        guard ThermalEvaluationPolicy.validDate(now) else { return }
        let cutoff = now.addingTimeInterval(-ThermalEvaluationPolicy.retention)
        try modelContext.delete(model: Stored.self, where: #Predicate { $0.issuedAt < cutoff })
        let limit = min(max(maximumRecords, 1), ThermalEvaluationPolicy.maximumRecords)
        // Fetch bounded pages even when opening an unexpectedly large store.
        var excess = FetchDescriptor<Stored>(sortBy: [SortDescriptor(\.issuedAt, order: .reverse)])
        excess.fetchOffset = limit
        excess.fetchLimit = 256
        while true {
            let rows = try modelContext.fetch(excess)
            guard !rows.isEmpty else { break }
            for row in rows { modelContext.delete(row) }
            try modelContext.save()
        }
        if modelContext.hasChanges { try modelContext.save() }
    }

    private func protectFiles() {
        for configuration in modelContainer.configurations where !configuration.isStoredInMemoryOnly {
            for suffix in ["", "-wal", "-shm"] {
                let path = configuration.url.path + suffix
                if FileManager.default.fileExists(atPath: path) {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
                }
            }
        }
    }
}
