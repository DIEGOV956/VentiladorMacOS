import Foundation

struct PersistentThermalSnapshot: Sendable {
    let timestamp: Date
    let composite: Double
    let maximum: Double
    let categoryTemperatures: [SensorCategory: Double]
    let fans: [Fan]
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
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard let header = lines.first else { return }
        let cutoff = now.addingTimeInterval(-retention)
        let retained = lines.dropFirst().filter { line in
            guard let first = line.split(separator: ",", maxSplits: 1).first,
                  let date = try? Self.isoStyle.parse(
                    String(first).replacingOccurrences(of: "\"", with: "")
                  ) else {
                return false
            }
            return date >= cutoff
        }
        let bounded = retained.suffix(maximumRows)
        let output = ([String(header)] + bounded.map(String.init)).joined(separator: "\n") + "\n"
        try Data(output.utf8).write(to: fileURL, options: .atomic)
    }

    private static func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func escape(_ value: String) -> String {
        guard value.contains(",") || value.contains("\"") || value.contains("\n") else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static let isoStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
}
