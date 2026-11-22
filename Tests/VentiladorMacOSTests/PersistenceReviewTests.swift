import XCTest
@testable import VentiladorMacOS

final class PersistenceReviewTests: XCTestCase {
    func testExportToHistoryItselfPreservesItsContents() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("thermal_history.csv")
        let history = PersistentThermalHistory(fileURL: file)
        let expected = try writeHistory(to: file, composites: [42, 61])

        try await history.export(to: file)

        XCTAssertEqual(try Data(contentsOf: file), expected)
    }

    func testExportThroughSymlinkToHistoryPreservesItsContents() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("thermal_history.csv")
        let alias = directory.appendingPathComponent("alias.csv")
        let history = PersistentThermalHistory(fileURL: file)
        let expected = try writeHistory(to: file, composites: [55])
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)

        try await history.export(to: alias)

        XCTAssertEqual(try Data(contentsOf: file), expected)
        XCTAssertEqual(try Data(contentsOf: alias), expected)
    }

    func testExportReplacesExistingFileWithCompletePrivateCopy() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("thermal_history.csv")
        let destination = directory.appendingPathComponent("export.csv")
        let history = PersistentThermalHistory(fileURL: file)
        let expected = try writeHistory(to: file, composites: [48, 52])
        try Data("previous export".utf8).write(to: destination)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)

        try await history.export(to: destination)

        XCTAssertEqual(try Data(contentsOf: destination), expected)
        XCTAssertEqual(try Data(contentsOf: file), expected)
        let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 2)
    }

    func testExportOfSymlinkedSourceIsIndependentSnapshot() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("original.csv")
        let alias = directory.appendingPathComponent("alias.csv")
        let destination = directory.appendingPathComponent("export.csv")
        let expected = try writeHistory(to: original, composites: [48, 52])
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: original)
        let history = PersistentThermalHistory(fileURL: alias)

        try await history.export(to: destination)
        _ = try writeHistory(to: original, composites: [99])

        XCTAssertEqual(try Data(contentsOf: destination), expected)
        let values = try destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        XCTAssertEqual(values.isRegularFile, true)
        XCTAssertEqual(values.isSymbolicLink, false)
    }

    func testExportRejectsDirectoryWithoutRemovingItsContents() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("thermal_history.csv")
        let destination = directory.appendingPathComponent("existing", isDirectory: true)
        let history = PersistentThermalHistory(fileURL: file)
        _ = try writeHistory(to: file, composites: [48])
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let original = destination.appendingPathComponent("keep.txt")
        let expected = Data("existing contents".utf8)
        try expected.write(to: original)

        do {
            try await history.export(to: destination)
            XCTFail("An export destination must be a file")
        } catch {
            XCTAssertEqual((error as NSError).code, CocoaError.fileWriteFileExists.rawValue)
        }

        XCTAssertEqual(try Data(contentsOf: original), expected)
    }

    func testTailReadKeepsRecordAtExactByteBoundary() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("thermal_history.csv")
        let history = PersistentThermalHistory(fileURL: file)
        _ = try writeHistory(to: file, composites: [42, 61])
        let finalRow = csvRow(composite: 61)

        let records = try await history.recentRecords(
            since: .distantPast,
            maximumBytes: finalRow.utf8.count
        )

        XCTAssertEqual(records.map(\.composite), [61])
    }

    func testTailReadDiscardsPartialFirstRecord() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("thermal_history.csv")
        let history = PersistentThermalHistory(fileURL: file)
        _ = try writeHistory(to: file, composites: [42, 61])
        let finalRow = csvRow(composite: 61)

        let records = try await history.recentRecords(
            since: .distantPast,
            maximumBytes: finalRow.utf8.count + 4
        )

        XCTAssertEqual(records.map(\.composite), [61])
    }

    func testTailReadStartingAtNewlineKeepsFollowingRecord() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("thermal_history.csv")
        let history = PersistentThermalHistory(fileURL: file)
        _ = try writeHistory(to: file, composites: [42, 61])
        let finalRow = csvRow(composite: 61)

        let records = try await history.recentRecords(
            since: .distantPast,
            maximumBytes: finalRow.utf8.count + 1
        )

        XCTAssertEqual(records.map(\.composite), [61])
    }

    func testRecordLimitCountsValidRecordsInsteadOfDamagedTrailingRows() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("thermal_history.csv")
        let history = PersistentThermalHistory(fileURL: file)
        var data = try writeHistory(to: file, composites: [42, 61])
        data.append(Data("incomplete row\n".utf8))
        try data.write(to: file)

        let records = try await history.recentRecords(since: .distantPast, limit: 2)

        XCTAssertEqual(records.map(\.composite), [42, 61])
    }

    func testHistoryCreatesMissingParentDirectory() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("nested/history.csv")
        let history = PersistentThermalHistory(fileURL: file)

        let records = try await history.recentRecords(since: .distantPast)

        XCTAssertTrue(records.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor
    func testNonPersistentProfileStoreSupportsLocalEdits() throws {
        let store = CoolingProfileStore(persistenceEnabled: false)
        XCTAssertEqual(store.selectedProfileID, FanControlProfile.unifiedIntelligent.id)
        XCTAssertEqual(store.adaptiveProfiles.map(\.id), [FanControlProfile.unifiedIntelligent.id])
        let initialCount = store.profiles.count
        var profile = try XCTUnwrap(store.addFixedSpeedProfile(name: "Preview profile", rpm: 2_400))
        XCTAssertEqual(store.selectedProfileID, profile.id)
        XCTAssertEqual(store.profiles.count, initialCount + 1)

        profile.name = "Edited locally"
        store.update(profile)
        XCTAssertEqual(store.selectedProfile?.name, "Edited locally")
        store.delete(profile)

        XCTAssertEqual(store.profiles.count, initialCount)
        XCTAssertEqual(store.selectedProfileID, FanControlProfile.unifiedIntelligent.id)
    }

    @MainActor
    func testProfileWriterIgnoresOlderSnapshotForSameFile() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("profiles.json")
        let writer = ProfilePersistenceWriter()
        var latest = FanControlProfile.unifiedIntelligent
        latest.name = "Latest"
        var older = latest
        older.name = "Older"

        await writer.save(profiles: [latest], to: file, generation: 2)
        await writer.save(profiles: [older], to: file, generation: 1)

        let profiles = try JSONDecoder().decode([FanControlProfile].self, from: Data(contentsOf: file))
        XCTAssertEqual(profiles.map(\.name), ["Latest"])
    }

    @MainActor
    func testProfileWriterTracksIndependentFilesSeparately() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first.json")
        let second = directory.appendingPathComponent("second.json")
        let writer = ProfilePersistenceWriter()
        let profile = FanControlProfile.unifiedIntelligent

        await writer.save(profiles: [profile], to: first, generation: 50)
        await writer.save(profiles: [profile], to: second, generation: 1)

        let profiles = try JSONDecoder().decode([FanControlProfile].self, from: Data(contentsOf: second))
        XCTAssertEqual(profiles.map(\.id), [profile.id])
    }

    private func writeHistory(to file: URL, composites: [Double]) throws -> Data {
        let categories = SensorCategory.allCases.map(\.rawValue).joined(separator: ",")
        let header = "timestamp,composite_c,max_c,\(categories),fan_actual_rpm,fan_target_rpm,fan_modes\n"
        let data = Data((header + composites.map(csvRow).joined()).utf8)
        try data.write(to: file)
        return data
    }

    private func csvRow(composite: Double) -> String {
        PersistentThermalHistory.csvRow(PersistentThermalSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_800_000_000),
            composite: composite,
            maximum: composite + 3,
            categoryTemperatures: [:],
            fans: []
        ))
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PersistenceReviewTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
