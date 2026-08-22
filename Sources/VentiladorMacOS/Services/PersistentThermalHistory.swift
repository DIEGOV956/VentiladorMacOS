import Foundation

struct PersistentThermalSnapshot: Sendable {
    let timestamp: Date
    let composite: Double
    let maximum: Double
    let categoryTemperatures: [SensorCategory: Double]
    let fans: [Fan]
}

struct PersistentThermalRecord: Sendable {
    let timestamp: Date
    let composite: Double
    let maximum: Double
    let categoryTemperatures: [SensorCategory: Double]
    let averageActualRPM: Double?
    let averageTargetRPM: Double?
    let fanModes: [String]
}

actor PersistentThermalHistory {
    static let shared = PersistentThermalHistory()

    private let fileURL: URL
    private let retention: TimeInterval = 30 * 24 * 60 * 60
    private let maximumRows = 260_000
    private let maintenanceFileSize: Int64 = 64 * 1024 * 1024
    private var lastMaintenance: Date {
        get {
            let timestamp = UserDefaults.standard.double(forKey: "thermalHistoryLastMaintenance")
            return timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : Date.distantPast
        }
        set {
            UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: "thermalHistoryLastMaintenance")
        }
    }

    init(fileURL: URL = AppDataLocations.applicationSupportDirectory.appendingPathComponent("thermal_history.csv")) {
        self.fileURL = fileURL
    }

    func append(_ snapshot: PersistentThermalSnapshot) throws {
        try prepareFileIfNeeded()
        let row = Self.csvRow(snapshot)
        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(row.utf8))

        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let currentSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        if Date().timeIntervalSince(lastMaintenance) > 6 * 60 * 60 || currentSize > maintenanceFileSize {
            try pruneExpiredRows(now: snapshot.timestamp)
            lastMaintenance = Date()
        }
    }

    func export(to destination: URL) throws {
        try prepareFileIfNeeded()
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: fileURL, to: destination)
    }

    /// Reads only the tail of the CSV. This makes the 24-hour dashboard and
    /// historical intelligence inexpensive even after months of samples.
    func recentRecords(
        since cutoff: Date,
        limit: Int = 20_000,
        maximumBytes: Int = 8 * 1024 * 1024
    ) throws -> [PersistentThermalRecord] {
        guard limit > 0, maximumBytes > 0 else { return [] }
        try prepareFileIfNeeded()
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let endOffset = try handle.seekToEnd()
        let byteCount = UInt64(maximumBytes)
        let startOffset = endOffset > byteCount ? endOffset - byteCount : 0
        try handle.seek(toOffset: startOffset)
        let data = try handle.readToEnd() ?? Data()
        guard !data.isEmpty else { return [] }

        var lines = String(decoding: data, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
        if startOffset > 0, !lines.isEmpty {
            // The first line may begin in the middle of a CSV record.
            lines.removeFirst()
        }

        return lines.suffix(limit).compactMap { line in
            Self.parseRecord(String(line), cutoff: cutoff)
        }
    }

    func diagnostics() -> [String: String] {
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        return [
            "path": fileURL.lastPathComponent,
            "sizeBytes": String(size),
            "retentionDays": "30"
        ]
    }

    static func csvRow(_ snapshot: PersistentThermalSnapshot) -> String {
        let temperatures = SensorCategory.allCases.map { category in
            Self.number(snapshot.categoryTemperatures[category])
        }
        let actual = snapshot.fans.map { Self.number($0.actualRPM) }.joined(separator: "|")
        let targets = snapshot.fans.map { Self.number($0.targetRPM) }.joined(separator: "|")
        let modes = snapshot.fans.map { $0.mode.rawValue }.joined(separator: "|")
        let values = [
            snapshot.timestamp.formatted(Self.isoStyle),
            Self.number(snapshot.composite),
            Self.number(snapshot.maximum)
        ] + temperatures + [actual, targets, modes]
        return values.map(Self.escape).joined(separator: ",") + "\n"
    }

    private func prepareFileIfNeeded() throws {
        try prepareFileIfNeeded(canQuarantineInaccessibleFile: true)
    }

    private func prepareFileIfNeeded(canQuarantineInaccessibleFile: Bool) throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let prefix: Data
            do {
                let handle = try FileHandle(forReadingFrom: fileURL)
                defer { try? handle.close() }
                prefix = try handle.read(upToCount: 32) ?? Data()
            } catch {
                // Builds before 3.1.3 used completeFileProtection, which can
                // leave an unreadable file on macOS 26. Preserve it for manual
                // recovery and continue with a fresh owner-only history file.
                guard canQuarantineInaccessibleFile else { throw error }
                let quarantine = fileURL.deletingPathExtension()
                    .appendingPathExtension("inaccessible-\(Int(Date().timeIntervalSince1970)).csv")
                try FileManager.default.moveItem(at: fileURL, to: quarantine)
                return try prepareFileIfNeeded(canQuarantineInaccessibleFile: false)
            }
            guard String(decoding: prefix, as: UTF8.self).hasPrefix("timestamp,composite_c,max_c,") else {
                let quarantine = fileURL.deletingPathExtension()
                    .appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).csv")
                try FileManager.default.moveItem(at: fileURL, to: quarantine)
                return try prepareFileIfNeeded(canQuarantineInaccessibleFile: false)
            }
            return
        }
        let categories = SensorCategory.allCases.map(\.rawValue).joined(separator: ",")
        let header = "timestamp,composite_c,max_c,\(categories),fan_actual_rpm,fan_target_rpm,fan_modes\n"
        // macOS stores this file in the user's protected Application Support
        // directory. `completeFileProtection` is an iOS-style option and can
        // make atomic replacement fail with EPERM on macOS temporary volumes.
        try Data(header.utf8).write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func pruneExpiredRows(now: Date) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return }
        let tmpURL = fileURL.appendingPathExtension("prune")
        defer { try? fm.removeItem(at: tmpURL) }

        guard let readHandle = FileHandle(forReadingAtPath: fileURL.path) else { return }
        defer { readHandle.closeFile() }

        fm.createFile(atPath: tmpURL.path, contents: nil)
        guard let writeHandle = FileHandle(forWritingAtPath: tmpURL.path) else { return }
        defer { writeHandle.closeFile() }

        let cutoff = now.addingTimeInterval(-retention)
        let chunkSize = 64 * 1024 // 64 KB chunks
        var residual = Data()
        var isFirstLine = true
        var rowsWritten = 0

        while true {
            let chunk = readHandle.readData(ofLength: chunkSize)
            if chunk.isEmpty && residual.isEmpty { break }
            var working = residual + chunk
            residual = Data()

            while let newlineRange = working.range(of: Data("\n".utf8)) {
                let lineData = working[working.startIndex..<newlineRange.lowerBound]
                working = working[newlineRange.upperBound...]

                guard let lineStr = String(data: Data(lineData), encoding: .utf8) else { continue }

                if isFirstLine {
                    // Always keep header
                    writeHandle.write(Data((lineStr + "\n").utf8))
                    isFirstLine = false
                    continue
                }

                // Parse date from first CSV column
                let first = lineStr.split(separator: ",", maxSplits: 1).first.map(String.init) ?? ""
                let cleaned = first.replacingOccurrences(of: "\"", with: "")
                guard let date = try? Self.isoStyle.parse(cleaned),
                      date >= cutoff else { continue }

                rowsWritten += 1
                if rowsWritten > maximumRows { continue }
                writeHandle.write(Data((lineStr + "\n").utf8))
            }

            if chunk.isEmpty {
                // Process any remaining data without newline
                if !working.isEmpty, let lineStr = String(data: Data(working), encoding: .utf8), !lineStr.isEmpty {
                    if !isFirstLine {
                        let first = lineStr.split(separator: ",", maxSplits: 1).first.map(String.init) ?? ""
                        let cleaned = first.replacingOccurrences(of: "\"", with: "")
                        if let date = try? Self.isoStyle.parse(cleaned), date >= cutoff, rowsWritten < maximumRows {
                            writeHandle.write(Data((lineStr + "\n").utf8))
                        }
                    }
                }
                break
            } else {
                residual = Data(working)
            }
        }

        writeHandle.closeFile()
        readHandle.closeFile()
        _ = try fm.replaceItemAt(fileURL, withItemAt: tmpURL)
    }

    private static func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func escape(_ value: String) -> String {
        guard value.contains(",") || value.contains("\"") || value.contains("\n") else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func parseRecord(_ line: String, cutoff: Date) -> PersistentThermalRecord? {
        guard !line.hasPrefix("timestamp,"),
              !line.contains("\"") else { return nil }
        let columns = line.split(separator: ",", omittingEmptySubsequences: false)
        let requiredColumns = 3 + SensorCategory.allCases.count
        guard columns.count >= requiredColumns,
              let timestamp = try? isoStyle.parse(String(columns[0])),
              timestamp >= cutoff,
              let composite = Double(columns[1]),
              let maximum = Double(columns[2]),
              composite.isFinite,
              maximum.isFinite else { return nil }

        var categoryTemperatures: [SensorCategory: Double] = [:]
        for (offset, category) in SensorCategory.allCases.enumerated() {
            if let value = Double(columns[3 + offset]), value.isFinite {
                categoryTemperatures[category] = value
            }
        }
        let averageActualRPM = averagePipeSeparatedNumbers(
            columns.count > requiredColumns ? String(columns[requiredColumns]) : ""
        )
        let averageTargetRPM = averagePipeSeparatedNumbers(
            columns.count > requiredColumns + 1 ? String(columns[requiredColumns + 1]) : ""
        )
        let fanModes = columns.count > requiredColumns + 2
            ? String(columns[requiredColumns + 2]).split(separator: "|").map(String.init)
            : []
        return PersistentThermalRecord(
            timestamp: timestamp,
            composite: composite,
            maximum: maximum,
            categoryTemperatures: categoryTemperatures,
            averageActualRPM: averageActualRPM,
            averageTargetRPM: averageTargetRPM,
            fanModes: fanModes
        )
    }

    private static func averagePipeSeparatedNumbers(_ raw: String) -> Double? {
        let values = raw.split(separator: "|").compactMap { value -> Double? in
            guard let number = Double(value), number.isFinite, number >= 0 else { return nil }
            return number
        }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    private static let isoStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
}
