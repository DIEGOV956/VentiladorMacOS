import Foundation
import VentiladorSMCCore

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
    private let maximumRows: Int
    private let persistsMaintenance: Bool
    private var lastMaintenance: Date
    private var nextSizeMaintenance: UInt64 = 64 * 1024 * 1024
    private static let maintenanceFileSize: UInt64 = 64 * 1024 * 1024
    private static let streamingChunkSize = 64 * 1024
    private static let maximumCSVLineBytes = 64 * 1024

    init(fileURL: URL? = nil, maximumRows: Int = 260_000) {
        self.maximumRows = max(1, maximumRows)
        if let fileURL {
            self.fileURL = fileURL
            persistsMaintenance = false
            lastMaintenance = .distantPast
        } else {
            let defaultURL = AppDataLocations.applicationSupportDirectory
                .appendingPathComponent("thermal_history.csv")
            self.fileURL = defaultURL
            persistsMaintenance = true
            let timestamp = UserDefaults.standard.double(forKey: "thermalHistoryLastMaintenance")
            lastMaintenance = timestamp.isFinite && timestamp > 0
                ? Date(timeIntervalSince1970: timestamp)
                : .distantPast
            Self.seedFromBaselineIfNeeded(targetURL: defaultURL)
        }
    }

    private static func seedFromBaselineIfNeeded(targetURL: URL) {
        guard !FileManager.default.fileExists(atPath: targetURL.path) else { return }
        if let bundled = Bundle.main.url(forResource: "thermal_history", withExtension: "csv"),
           FileManager.default.fileExists(atPath: bundled.path) {
            try? FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: bundled, to: targetURL)
        }
    }

    func append(_ snapshot: PersistentThermalSnapshot) throws {
        try prepareFileIfNeeded()
        var row = Data(Self.csvRow(snapshot).utf8)
        let handle = try FileHandle(forUpdating: fileURL)
        defer { try? handle.close() }
        let previousSize = try handle.seekToEnd()
        if previousSize > 0 {
            try handle.seek(toOffset: previousSize - 1)
            if try handle.read(upToCount: 1)?.first != 0x0a {
                // A prior interrupted write must not absorb the new sample.
                row.insert(0x0a, at: row.startIndex)
            }
            try handle.seek(toOffset: previousSize)
        }
        try handle.write(contentsOf: row)
        try handle.close()

        let currentSize = previousSize + UInt64(row.count)
        if Date().timeIntervalSince(lastMaintenance) > 6 * 60 * 60 || currentSize > nextSizeMaintenance {
            let retainedSize = try pruneExpiredRows(now: snapshot.timestamp)
            nextSizeMaintenance = Self.maintenanceSizeThreshold(afterRetainingBytes: retainedSize)
            lastMaintenance = Date()
            if persistsMaintenance {
                UserDefaults.standard.set(lastMaintenance.timeIntervalSince1970, forKey: "thermalHistoryLastMaintenance")
            }
        }
    }

    static func maintenanceSizeThreshold(afterRetainingBytes size: UInt64) -> UInt64 {
        // A valid retained file can remain larger than 64 MiB. Avoid scanning
        // it again on every append; allow another 8 MiB of growth while the
        // six-hour maintenance deadline remains active.
        let (grownSize, overflow) = size.addingReportingOverflow(8 * 1024 * 1024)
        return overflow ? .max : max(maintenanceFileSize, grownSize)
    }

    func export(to destination: URL) throws {
        try prepareFileIfNeeded()
        let source = fileURL.standardizedFileURL.resolvingSymlinksInPath()
        let target = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard source != target else { return }

        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path),
           try destination.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            throw CocoaError(.fileWriteFileExists)
        }
        let staged = destination.deletingLastPathComponent()
            .appendingPathComponent(".thermal-history-export-\(UUID().uuidString).csv")
        defer { try? fm.removeItem(at: staged) }
        try fm.copyItem(at: source, to: staged)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
        // Preserve an existing export until the complete replacement is ready.
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staged, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: staged, to: destination)
        }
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
        var firstLineIsPartial = false
        if startOffset > 0 {
            try handle.seek(toOffset: startOffset - 1)
            firstLineIsPartial = try handle.read(upToCount: 1)?.first != 0x0a
        } else {
            try handle.seek(toOffset: startOffset)
        }
        let data = try handle.readToEnd() ?? Data()
        guard !data.isEmpty else { return [] }

        let decoded = String(decoding: data, as: UTF8.self)
        var tail = decoded[...]
        if firstLineIsPartial {
            // Discard a partial record, but retain a row whose first byte was
            // exactly at the start of the bounded read. Trim before splitting
            // so a read starting at the newline keeps the following record.
            guard let newline = tail.firstIndex(of: "\n") else { return [] }
            tail = tail[tail.index(after: newline)...]
        }

        let lines = tail.split(separator: "\n", omittingEmptySubsequences: true)
        let records = lines.reversed().lazy.compactMap { line in
            Self.parseRecord(String(line), cutoff: cutoff)
        }.prefix(limit)
        return Array(records.reversed())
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
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        // macOS stores this file in the user's protected Application Support
        // directory. `completeFileProtection` is an iOS-style option and can
        // make atomic replacement fail with EPERM on macOS temporary volumes.
        try Data(header.utf8).write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func pruneExpiredRows(now: Date) throws -> UInt64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return 0 }
        let stagedURL = fileURL.appendingPathExtension("prune-\(UUID().uuidString)")
        let cappedURL = fileURL.appendingPathExtension("prune-capped-\(UUID().uuidString)")
        defer {
            try? fm.removeItem(at: stagedURL)
            try? fm.removeItem(at: cappedURL)
        }
        guard fm.createFile(atPath: stagedURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let writeHandle = try FileHandle(forWritingTo: stagedURL)
        defer { try? writeHandle.close() }
        let cutoff = now.addingTimeInterval(-retention)
        var header: String?
        var retainedOffsets: [UInt64] = []
        var nextOldestIndex = 0
        var exceededRowLimit = false
        var stagedSize: UInt64 = 0
        var buffer = Data()
        buffer.reserveCapacity(Self.streamingChunkSize)

        // Scan and parse the original only once. The ring keeps at most one
        // UInt64 offset per retained row, rather than holding the row strings.
        try forEachCSVLine { line in
            guard let line else {
                // An unreadable physical header must not promote the first
                // data row into its place and publish a headerless history.
                guard header != nil else { throw CocoaError(.fileReadCorruptFile) }
                return
            }
            if header == nil {
                guard line.hasPrefix("timestamp,composite_c,max_c,") else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                header = line
            } else {
                // Damaged rows must not consume the row budget and evict
                // samples that the dashboard can actually read.
                guard Self.validatedRecordFields(line, cutoff: cutoff) != nil else { return }
                if retainedOffsets.count < maximumRows {
                    retainedOffsets.append(stagedSize)
                } else {
                    exceededRowLimit = true
                    retainedOffsets[nextOldestIndex] = stagedSize
                    nextOldestIndex = (nextOldestIndex + 1) % maximumRows
                }
            }
            buffer.append(contentsOf: line.utf8)
            buffer.append(0x0a)
            stagedSize += UInt64(line.utf8.count) + 1
            if buffer.count >= Self.streamingChunkSize {
                try writeHandle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        guard header != nil else { throw CocoaError(.fileReadCorruptFile) }
        if !buffer.isEmpty { try writeHandle.write(contentsOf: buffer) }
        try writeHandle.close()

        var publicationURL = stagedURL
        var retainedSize = stagedSize
        if exceededRowLimit, let header {
            guard fm.createFile(atPath: cappedURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let readHandle = try FileHandle(forReadingFrom: stagedURL)
            defer { try? readHandle.close() }
            let cappedHandle = try FileHandle(forWritingTo: cappedURL)
            defer { try? cappedHandle.close() }
            let headerData = Data((header + "\n").utf8)
            try cappedHandle.write(contentsOf: headerData)
            let firstRetainedOffset = retainedOffsets[nextOldestIndex]
            try readHandle.seek(toOffset: firstRetainedOffset)
            while let chunk = try readHandle.read(upToCount: Self.streamingChunkSize), !chunk.isEmpty {
                try cappedHandle.write(contentsOf: chunk)
            }
            try readHandle.close()
            try cappedHandle.close()
            retainedSize = UInt64(headerData.count) + stagedSize - firstRetainedOffset
            publicationURL = cappedURL
        }
        _ = try fm.replaceItemAt(fileURL, withItemAt: publicationURL, options: .usingNewMetadataOnly)
        return retainedSize
    }

    /// Emits nil for an invalid physical line, preserving its position so an
    /// invalid header cannot be confused with the first readable data row.
    private func forEachCSVLine(_ body: (String?) throws -> Void) throws {
        let readHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? readHandle.close() }
        var residual = Data()
        residual.reserveCapacity(Self.maximumCSVLineBytes)
        var discardingOversizedLine = false

        while let chunk = try readHandle.read(upToCount: Self.streamingChunkSize), !chunk.isEmpty {
            var lineStart = chunk.startIndex
            // Visit each byte once; taking a new Data suffix for every row
            // used to repeatedly copy the remainder of the entire chunk.
            for index in chunk.indices where chunk[index] == 0x0a {
                let segment = chunk[lineStart..<index]
                let line: String?
                if discardingOversizedLine || segment.count > Self.maximumCSVLineBytes - residual.count {
                    line = nil
                } else if residual.isEmpty {
                    line = String(data: segment, encoding: .utf8)
                } else {
                    residual.append(contentsOf: segment)
                    line = String(data: residual, encoding: .utf8)
                }
                residual.removeAll(keepingCapacity: true)
                discardingOversizedLine = false
                try body(line)
                lineStart = chunk.index(after: index)
            }
            if lineStart < chunk.endIndex, !discardingOversizedLine {
                let segment = chunk[lineStart..<chunk.endIndex]
                if segment.count > Self.maximumCSVLineBytes - residual.count {
                    residual.removeAll(keepingCapacity: true)
                    discardingOversizedLine = true
                } else {
                    residual.append(contentsOf: segment)
                }
            }
        }
        if discardingOversizedLine {
            try body(nil)
        } else if !residual.isEmpty {
            try body(String(data: residual, encoding: .utf8))
        }
    }

    private static func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func escape(_ value: String) -> String {
        guard value.contains(",") || value.contains("\"") || value.contains("\n") else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func splitCSVFields(_ line: String) -> [String] {
        var cleanLine = line[...]
        if cleanLine.hasSuffix("\r") {
            cleanLine = cleanLine.dropLast()
        }
        // The writer emits unquoted numeric rows. Keep that common path
        // inexpensive now that maintenance also validates their fields.
        if !cleanLine.contains("\"") {
            return cleanLine.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        }
        var fields: [String] = []
        fields.reserveCapacity(12)

        var idx = cleanLine.startIndex
        var fieldStart = idx
        var hasQuotes = false
        var inQuotes = false
        var unescaped = ""

        while idx < cleanLine.endIndex {
            let ch = cleanLine[idx]
            if ch == "\"" {
                if !hasQuotes && idx == fieldStart {
                    hasQuotes = true
                    inQuotes = true
                    idx = cleanLine.index(after: idx)
                    continue
                } else if inQuotes {
                    let next = cleanLine.index(after: idx)
                    if next < cleanLine.endIndex && cleanLine[next] == "\"" {
                        unescaped.append("\"")
                        idx = cleanLine.index(after: next)
                        continue
                    } else {
                        inQuotes = false
                        idx = next
                        continue
                    }
                } else {
                    if !hasQuotes {
                        hasQuotes = true
                        unescaped.removeAll(keepingCapacity: true)
                        unescaped.append(contentsOf: cleanLine[fieldStart..<idx])
                    }
                    unescaped.append("\"")
                    idx = cleanLine.index(after: idx)
                    continue
                }
            } else if ch == "," && !inQuotes {
                if hasQuotes {
                    fields.append(unescaped)
                    unescaped.removeAll(keepingCapacity: true)
                } else {
                    fields.append(String(cleanLine[fieldStart..<idx]))
                }
                idx = cleanLine.index(after: idx)
                fieldStart = idx
                hasQuotes = false
            } else {
                if hasQuotes {
                    unescaped.append(ch)
                }
                idx = cleanLine.index(after: idx)
            }
        }

        if hasQuotes {
            fields.append(unescaped)
        } else {
            fields.append(String(cleanLine[fieldStart..<idx]))
        }
        return fields
    }

    private static func validatedRecordFields(
        _ line: String,
        cutoff: Date
    ) -> (columns: [String], timestamp: Date, composite: Double, maximum: Double)? {
        guard !line.hasPrefix("timestamp,") else { return nil }
        let columns = splitCSVFields(line)
        let requiredColumns = 3 + SensorCategory.allCases.count
        guard columns.count >= requiredColumns,
              let timestamp = try? isoStyle.parse(columns[0]),
              timestamp >= cutoff,
              let composite = Double(columns[1]),
              let maximum = Double(columns[2]),
              composite.isFinite,
              maximum.isFinite,
              ThermalSignalPolicy.validTemperatureRange.contains(composite),
              ThermalSignalPolicy.validTemperatureRange.contains(maximum) else { return nil }
        return (columns, timestamp, composite, maximum)
    }

    private static func parseRecord(_ line: String, cutoff: Date) -> PersistentThermalRecord? {
        guard let fields = validatedRecordFields(line, cutoff: cutoff) else { return nil }
        let columns = fields.columns
        let requiredColumns = 3 + SensorCategory.allCases.count

        var categoryTemperatures: [SensorCategory: Double] = [:]
        for (offset, category) in SensorCategory.allCases.enumerated() {
            if let value = Double(columns[3 + offset]), value.isFinite,
               ThermalSignalPolicy.validTemperatureRange.contains(value) {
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
            timestamp: fields.timestamp,
            composite: fields.composite,
            maximum: fields.maximum,
            categoryTemperatures: categoryTemperatures,
            averageActualRPM: averageActualRPM,
            averageTargetRPM: averageTargetRPM,
            fanModes: fanModes
        )
    }

    private static func averagePipeSeparatedNumbers(_ raw: String) -> Double? {
        let values = raw.split(separator: "|").compactMap { value -> Double? in
            guard let number = Double(value), SMCKit.isValidFanSpeed(number) else { return nil }
            return number
        }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    private static let isoStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
}
