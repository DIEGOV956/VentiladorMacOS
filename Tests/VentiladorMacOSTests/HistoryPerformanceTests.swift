import XCTest
@testable import VentiladorMacOS

final class HistoryPerformanceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testPruningKeepsNewestRowsAndTheirPeaksAfterMultipleRingWraps() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.csv")
        let samples: [PersistentThermalSnapshot] = (1...12).map { index in
            let temp: Double = (index == 10) ? 101.0 : Double(40 + index)
            let age: Double = Double(20 - index)
            return snapshot(temperature: temp, age: age)
        }
        let appended = snapshot(temperature: 67)
        try writeFixture(to: file, rows: samples.map(PersistentThermalHistory.csvRow))
        let history = PersistentThermalHistory(fileURL: file, maximumRows: 5)

        try await history.append(appended)

        let records = try await history.recentRecords(since: .distantPast)
        XCTAssertEqual(records.map(\.composite), [49, 101, 51, 52, 67])
        XCTAssertEqual(records.map(\.maximum).max(), 104)
        let expected = header + (Array(samples.suffix(4)) + [appended])
            .map(PersistentThermalHistory.csvRow).joined()
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), expected)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["history.csv"])
    }

    func testPruningAtExactRowLimitRetainsEveryEligibleRow() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.csv")
        let samples = [snapshot(temperature: 42), snapshot(temperature: 99)]
        try writeFixture(to: file, rows: samples.map(PersistentThermalHistory.csvRow))
        let history = PersistentThermalHistory(fileURL: file, maximumRows: 3)

        try await history.append(snapshot(temperature: 55))

        let records = try await history.recentRecords(since: .distantPast)
        XCTAssertEqual(records.map(\.composite), [42, 99, 55])
    }

    func testPruningWithSingleRowCapacityKeepsTheLatestSample() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.csv")
        try writeFixture(to: file, rows: [snapshot(temperature: 80), snapshot(temperature: 90)]
            .map(PersistentThermalHistory.csvRow))
        let history = PersistentThermalHistory(fileURL: file, maximumRows: 1)

        try await history.append(snapshot(temperature: 65))

        let records = try await history.recentRecords(since: .distantPast)
        XCTAssertEqual(records.map(\.composite), [65])
    }

    func testPruningDoesNotLetDamagedRowsDisplaceValidSamples() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.csv")
        let firstRow = PersistentThermalHistory.csvRow(snapshot(temperature: 47))
        let timestamp = try XCTUnwrap(firstRow.split(separator: ",").first)
        let damagedRows = [
            "\(timestamp),10\n",
            firstRow.replacingOccurrences(of: ",47.00,", with: ",nan,"),
            firstRow.replacingOccurrences(of: ",50.00,", with: ",inf,")
        ]
        try writeFixture(to: file, rows: [firstRow] + damagedRows)
        let history = PersistentThermalHistory(fileURL: file, maximumRows: 2)
        let appended = snapshot(temperature: 56)

        try await history.append(appended)

        let records = try await history.recentRecords(since: .distantPast)
        XCTAssertEqual(records.map(\.composite), [47, 56])
        let expected = header + firstRow + PersistentThermalHistory.csvRow(appended)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), expected)
        let export = directory.appendingPathComponent("export.csv")
        try await history.export(to: export)
        XCTAssertEqual(try String(contentsOf: export, encoding: .utf8), expected)
    }

    func testPruningFiltersInterleavedExpiredRowsAndKeepsThirtyDayBoundary() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.csv")
        let thirtyDays: TimeInterval = 30 * 24 * 60 * 60
        let boundary = PersistentThermalHistory.csvRow(snapshot(temperature: 95, age: thirtyDays))
        let comma = try XCTUnwrap(boundary.firstIndex(of: ","))
        let quotedBoundary = "\"" + boundary[..<comma] + "\"" + boundary[comma...]
        let rows = [
            PersistentThermalHistory.csvRow(snapshot(temperature: 100, age: thirtyDays + 1)),
            PersistentThermalHistory.csvRow(snapshot(temperature: 42, age: 20)),
            String(quotedBoundary),
            PersistentThermalHistory.csvRow(snapshot(temperature: 103, age: thirtyDays + 10)),
            PersistentThermalHistory.csvRow(snapshot(temperature: 51, age: 30))
        ]
        try writeFixture(to: file, rows: rows)
        let history = PersistentThermalHistory(fileURL: file, maximumRows: 4)

        try await history.append(snapshot(temperature: 60))

        let records = try await history.recentRecords(since: .distantPast)
        XCTAssertEqual(records.map(\.composite), [42, 95, 51, 60])
        XCTAssertEqual(records[1].timestamp, now.addingTimeInterval(-thirtyDays))
    }

    func testStreamingPruningHandlesChunkBoundariesAndLargeDamagedLine() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.csv")
        let firstRow = PersistentThermalHistory.csvRow(snapshot(temperature: 47))
        let chunkSize = 64 * 1024
        let boundaryPadding = chunkSize - (header.utf8.count + firstRow.utf8.count) % chunkSize
        var data = Data((header + firstRow + String(repeating: "x", count: boundaryPadding - 1) + "\n").utf8)
        data.append(Data(PersistentThermalHistory.csvRow(snapshot(temperature: 101)).utf8))
        data.append(Data(("damaged," + String(repeating: "x", count: chunkSize * 2 + 7) + "\n").utf8))
        data.append(contentsOf: [0xff, 0xfe, 0x0a])
        data.append(Data(PersistentThermalHistory.csvRow(snapshot(temperature: 63)).utf8))
        try data.write(to: file)
        let history = PersistentThermalHistory(fileURL: file)

        try await history.append(snapshot(temperature: 56))

        let records = try await history.recentRecords(since: .distantPast)
        XCTAssertEqual(records.map(\.composite), [47, 101, 63, 56])
        XCTAssertEqual(records.map(\.maximum).max(), 104)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["history.csv"])
    }

    func testPruningBoundsPhysicalLinesAndRecoversAfterOversizedData() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.csv")
        let maximumLineBytes = 64 * 1024
        let boundaryRow = String(PersistentThermalHistory.csvRow(snapshot(temperature: 99)).dropLast())
        let boundedRow = boundaryRow + String(repeating: "x", count: maximumLineBytes - boundaryRow.utf8.count) + "\n"
        // This damaged row has a valid timestamp and numeric fields. A date
        // check alone would retain it despite its excessive physical size.
        let oversizedRow = String(PersistentThermalHistory.csvRow(snapshot(temperature: 102)).dropLast())
            + String(repeating: "x", count: maximumLineBytes * 4) + "\n"
        let rows = [
            PersistentThermalHistory.csvRow(snapshot(temperature: 47)),
            boundedRow,
            oversizedRow,
            PersistentThermalHistory.csvRow(snapshot(temperature: 63))
        ]
        try writeFixture(to: file, rows: rows)
        let history = PersistentThermalHistory(fileURL: file)

        try await history.append(snapshot(temperature: 56))

        let records = try await history.recentRecords(since: .distantPast)
        XCTAssertEqual(records.map(\.composite), [47, 99, 63, 56])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), header + [rows[0], boundedRow, rows[3],
            PersistentThermalHistory.csvRow(snapshot(temperature: 56))].joined())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["history.csv"])
    }

    func testAppendSeparatesCompleteUnterminatedLastRow() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.csv")
        let firstRow = PersistentThermalHistory.csvRow(snapshot(temperature: 47))
        try writeFixture(to: file, rows: [String(firstRow.dropLast())])
        let history = PersistentThermalHistory(fileURL: file)

        try await history.append(snapshot(temperature: 56))

        let records = try await history.recentRecords(since: .distantPast)
        XCTAssertEqual(records.map(\.composite), [47, 56])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8),
                       header + firstRow + PersistentThermalHistory.csvRow(snapshot(temperature: 56)))
    }

    func testAppendSeparatesTruncatedLastRowWithoutLosingTheNewSample() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.csv")
        let firstRow = PersistentThermalHistory.csvRow(snapshot(temperature: 47))
        let damagedRow = PersistentThermalHistory.csvRow(snapshot(temperature: 100))
        let comma = try XCTUnwrap(damagedRow.firstIndex(of: ","))
        let fragment = String(damagedRow[..<comma]) + ",10"
        try writeFixture(to: file, rows: [firstRow, fragment])
        let history = PersistentThermalHistory(fileURL: file)

        try await history.append(snapshot(temperature: 56))

        let records = try await history.recentRecords(since: .distantPast)
        XCTAssertEqual(records.map(\.composite), [47, 56])
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8)
            .hasSuffix("\n" + PersistentThermalHistory.csvRow(snapshot(temperature: 56))))
    }

    func testPruningPreservesOriginalWhenPhysicalHeaderContainsInvalidUTF8() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.csv")
        var original = Data(header.dropLast().utf8)
        original.append(contentsOf: [0xff, 0xfe, 0x0a])
        original.append(Data(PersistentThermalHistory.csvRow(snapshot(temperature: 47)).utf8))
        try original.write(to: file)
        let history = PersistentThermalHistory(fileURL: file)
        let appended = snapshot(temperature: 56)

        do {
            try await history.append(appended)
            XCTFail("Maintenance must reject an unreadable physical header")
        } catch {
            XCTAssertEqual((error as NSError).code, CocoaError.fileReadCorruptFile.rawValue)
        }

        original.append(Data(PersistentThermalHistory.csvRow(appended).utf8))
        XCTAssertEqual(try Data(contentsOf: file), original)
        let records = try await history.recentRecords(since: .distantPast)
        XCTAssertEqual(records.map(\.composite), [47, 56])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["history.csv"])
    }

    func testOrdinarySecondAppendDoesNotReplaceTheHistoryAgain() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.csv")
        let history = PersistentThermalHistory(fileURL: file)
        try await history.append(snapshot(temperature: 42))
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber

        try await history.append(snapshot(temperature: 61))

        let after = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        XCTAssertNotNil(before)
        XCTAssertEqual(before, after)
        let records = try await history.recentRecords(since: .distantPast)
        XCTAssertEqual(records.map(\.composite), [42, 61])
    }

    func testSizeMaintenanceGivesLargeRetainedFilesRoomToGrow() {
        let mebibyte: UInt64 = 1024 * 1024
        XCTAssertEqual(PersistentThermalHistory.maintenanceSizeThreshold(afterRetainingBytes: 1), 64 * mebibyte)
        XCTAssertEqual(PersistentThermalHistory.maintenanceSizeThreshold(afterRetainingBytes: 70 * mebibyte), 78 * mebibyte)
        XCTAssertEqual(PersistentThermalHistory.maintenanceSizeThreshold(afterRetainingBytes: .max), .max)
    }

    private var header: String {
        let categories = SensorCategory.allCases.map(\.rawValue).joined(separator: ",")
        return "timestamp,composite_c,max_c,\(categories),fan_actual_rpm,fan_target_rpm,fan_modes\n"
    }

    private func snapshot(temperature: Double, age: TimeInterval = 0) -> PersistentThermalSnapshot {
        PersistentThermalSnapshot(
            timestamp: now.addingTimeInterval(-age),
            composite: temperature,
            maximum: temperature + 3,
            categoryTemperatures: [:],
            fans: []
        )
    }

    private func writeFixture(to file: URL, rows: [String]) throws {
        try Data((header + rows.joined()).utf8).write(to: file)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryPerformanceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
