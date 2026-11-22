import Foundation

public struct AutomationProfileDescriptor: Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let isBuiltIn: Bool

    public init(id: UUID, name: String, isBuiltIn: Bool) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
    }
}

/// The extension receives aggregate telemetry only, never processes, learned
/// profiles, raw sensor logs or credentials. The timestamp is the sensor time.
public struct SharedThermalSnapshot: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let timestamp: Date
    public let compositeTemperature: Double
    public let maximumTemperature: Double
    public let actualFanRPMs: [Double]
    public let modeRawValue: String?
    public let profileName: String
    public let controlAuthorized: Bool
    public let profiles: [AutomationProfileDescriptor]

    public init(
        timestamp: Date, compositeTemperature: Double, maximumTemperature: Double,
        actualFanRPMs: [Double], modeRawValue: String?, profileName: String,
        controlAuthorized: Bool, profiles: [AutomationProfileDescriptor]
    ) {
        schemaVersion = 1
        self.timestamp = timestamp
        self.compositeTemperature = compositeTemperature
        self.maximumTemperature = maximumTemperature
        self.actualFanRPMs = actualFanRPMs
        self.modeRawValue = modeRawValue
        self.profileName = profileName
        self.controlAuthorized = controlAuthorized
        self.profiles = profiles
    }

    public var isValid: Bool {
        schemaVersion == 1 && timestamp.timeIntervalSince1970.isFinite
            && [compositeTemperature, maximumTemperature].allSatisfy { $0.isFinite && (5..<115).contains($0) }
            && actualFanRPMs.count <= 16 && actualFanRPMs.allSatisfy { $0.isFinite && (0...100_000).contains($0) }
            && profileName.count <= 256 && profiles.count <= 256
            && profiles.allSatisfy { !$0.name.isEmpty && $0.name.count <= 256 }
            && Set(profiles.map(\.id)).count == profiles.count
    }

    public func isFresh(at now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        return isValid && age.isFinite && (0...60).contains(age)
    }
}

public struct SharedSnapshotStore: Sendable {
    public static let appGroupInfoKey = "VentiladorAppGroupIdentifier"
    public static let maximumBytes = 128 * 1024
    public let directory: URL?

    public init(directory: URL?) { self.directory = directory }

    public static func configured(bundle: Bundle = .main) -> SharedSnapshotStore {
        guard let group = bundle.object(forInfoDictionaryKey: appGroupInfoKey) as? String,
            !group.isEmpty
        else { return SharedSnapshotStore(directory: nil) }
        return SharedSnapshotStore(
            directory: FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group))
    }

    private var snapshotURL: URL? { directory?.appendingPathComponent("thermal-widget-state.json") }

    @discardableResult
    public func write(_ snapshot: SharedThermalSnapshot) throws -> Bool {
        guard let snapshotURL, let directory else { return false }
        guard snapshot.isValid else { throw CocoaError(.fileWriteInvalidFileName) }
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= Self.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: snapshotURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: snapshotURL.path)
        return true
    }

    public func read() -> SharedThermalSnapshot? {
        guard let snapshotURL,
            let handle = try? FileHandle(forReadingFrom: snapshotURL)
        else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.maximumBytes + 1),
            data.count <= Self.maximumBytes,
            let value = try? JSONDecoder().decode(SharedThermalSnapshot.self, from: data),
            value.isValid
        else { return nil }
        return value
    }

    public func invalidate() {
        guard let snapshotURL else { return }
        try? FileManager.default.removeItem(at: snapshotURL)
    }
}
