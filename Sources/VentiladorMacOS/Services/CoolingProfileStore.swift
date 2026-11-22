import Foundation
import Combine

private enum CoolingProfilePersistencePolicy {
    static let maximumFileBytes = 1_000_000
    static let maximumProfileCount = 128
    static let maximumRulesPerProfile = 32
    static let maximumPointsPerRule = 64

    static func readValidatedSnapshot(from url: URL) throws -> (data: Data, profiles: [FanControlProfile]) {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber,
              size.int64Value > 0, size.int64Value <= Int64(maximumFileBytes) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumFileBytes + 1) ?? Data()
        guard !data.isEmpty, data.count <= maximumFileBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let profiles = try JSONDecoder().decode([FanControlProfile].self, from: data)
        try validate(profiles: profiles, encoded: data)
        return (data, profiles)
    }

    static func validate(profiles: [FanControlProfile], encoded: Data) throws {
        guard !encoded.isEmpty, encoded.count <= maximumFileBytes,
              !profiles.isEmpty, profiles.count <= maximumProfileCount,
              Set(profiles.map(\.id)).count == profiles.count,
              profiles.allSatisfy({ profile in
                  profile.rules.count <= maximumRulesPerProfile &&
                      Set(profile.rules.map(\.id)).count == profile.rules.count &&
                      profile.rules.allSatisfy {
                          $0.curve.count <= maximumPointsPerRule &&
                              Set($0.curve.map(\.id)).count == $0.curve.count
                      }
              }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
}

/// Serializes profile writes and ignores snapshots that are older than one
/// already accepted by the writer. Profile edits can arrive in quick
/// succession while a user drags a curve point; without this gate, detached
/// writes could complete out of order and restore stale data.
actor ProfilePersistenceWriter {
    private var latestGenerations: [URL: UInt64] = [:]

    func save(
        profiles: [FanControlProfile],
        to targetURL: URL,
        generation: UInt64
    ) {
        let target = targetURL.standardizedFileURL
        guard generation >= latestGenerations[target, default: 0] else { return }
        guard let data = try? JSONEncoder.pretty.encode(profiles),
              (try? CoolingProfilePersistencePolicy.validate(profiles: profiles, encoded: data)) != nil else { return }
        latestGenerations[target] = generation

        do {
            try FileManager.default.createDirectory(
                at: targetURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let backupURL = targetURL.appendingPathExtension("backup")
            if let previous = try? CoolingProfilePersistencePolicy.readValidatedSnapshot(from: targetURL) {
                // Never replace a usable backup with a corrupt primary or
                // remove it before the complete replacement is available.
                try previous.data.write(to: backupURL, options: .atomic)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: backupURL.path
                )
            }

            // Atomic replacement plus owner-only permissions is the portable
            // macOS protection model.
            try data.write(to: targetURL, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: targetURL.path
            )
            if (try? CoolingProfilePersistencePolicy.readValidatedSnapshot(from: backupURL)) == nil {
                try data.write(to: backupURL, options: .atomic)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: backupURL.path
                )
            }
        } catch {
            AppLogger.monitor.error(
                "Could not persist fan profiles: \(error.localizedDescription, privacy: .private)"
            )
        }
    }
}

@MainActor
final class CoolingProfileStore: ObservableObject {
    static let shared = CoolingProfileStore()

    @Published private(set) var profiles: [FanControlProfile] = []
    @Published var selectedProfileID: UUID? {
        didSet {
            guard persistenceEnabled, !isLoading else { return }
            preferences.set(selectedProfileID?.uuidString, forKey: "selectedFanProfileID")
        }
    }

    @Published var autoPowerSwitchEnabled: Bool = false {
        didSet {
            guard persistenceEnabled, !isLoading else { return }
            preferences.set(autoPowerSwitchEnabled, forKey: "autoPowerSwitchEnabled")
        }
    }

    @Published var acProfileID: UUID? = nil {
        didSet {
            guard persistenceEnabled, !isLoading else { return }
            preferences.set(acProfileID?.uuidString, forKey: "acProfileID")
        }
    }

    @Published var batteryProfileID: UUID? = nil {
        didSet {
            guard persistenceEnabled, !isLoading else { return }
            preferences.set(batteryProfileID?.uuidString, forKey: "batteryProfileID")
        }
    }

    private let persistenceEnabled: Bool
    private let storageDirectoryOverride: URL?
    private let preferences: UserDefaults
    private var isLoading = true
    // Leaves room for the unified controller and legacy built-ins when an
    // older installation already contains a large custom catalog.
    private static let maximumProfileCount = CoolingProfilePersistencePolicy.maximumProfileCount
    private static let maximumRulesPerProfile = CoolingProfilePersistencePolicy.maximumRulesPerProfile
    private static let maximumPointsPerRule = CoolingProfilePersistencePolicy.maximumPointsPerRule
    private static let persistenceWriter = ProfilePersistenceWriter()
    // All store instances share the writer, so they also share its sequence.
    // A freshly created store must not restart at generation 1 and have every
    // subsequent edit rejected as older than another instance's snapshots.
    private static var saveGeneration: UInt64 = 0
    private var pendingSaveTask: Task<Void, Never>?

    private var saveURL: URL {
        (storageDirectoryOverride ?? AppDataLocations.applicationSupportDirectory)
            .appendingPathComponent("fan_profiles.json")
    }

    init(
        persistenceEnabled: Bool = true,
        storageDirectory: URL? = nil,
        preferences: UserDefaults = .standard
    ) {
        self.persistenceEnabled = persistenceEnabled
        self.storageDirectoryOverride = storageDirectory
        self.preferences = preferences
        if !persistenceEnabled {
            profiles = FanControlProfile.builtIns
        } else {
            let url = saveURL
            if let saved = Self.loadValidatedProfiles(from: url) {
                profiles = saved.map(Self.sanitized)
            } else if let backup = Self.loadValidatedProfiles(from: url.appendingPathExtension("backup")) {
                if FileManager.default.fileExists(atPath: url.path) {
                    Self.quarantineCorruptFile(at: url)
                }
                profiles = backup.map(Self.sanitized)
            } else if storageDirectoryOverride == nil,
                      let bundled = Bundle.main.url(forResource: "fan_profiles", withExtension: "json"),
                      let saved = Self.loadValidatedProfiles(from: bundled) {
                profiles = saved.map(Self.sanitized)
            } else if storageDirectoryOverride == nil,
                      let devFallback = Self.loadValidatedProfiles(from: URL(fileURLWithPath: "Perfiles de Aprendizaje/fan_profiles.json")) {
                profiles = devFallback.map(Self.sanitized)
            } else {
                if FileManager.default.fileExists(atPath: url.path) {
                    Self.quarantineCorruptFile(at: url)
                }
                profiles = FanControlProfile.builtIns
            }
        }

        // Keep legacy built-ins readable for existing shortcuts and saved
        // data, while exposing only the unified Intelligent profile in the UI.
        if let idx = profiles.firstIndex(where: { $0.id == FanControlProfile.unifiedIntelligent.id }) {
            profiles[idx] = FanControlProfile.unifiedIntelligent
        } else {
            profiles.insert(FanControlProfile.unifiedIntelligent, at: 0)
        }

        // Keep legacy built-ins for migration and old shortcut IDs. Custom
        // curves remain available alongside the unified Intelligent profile.
        for builtIn in FanControlProfile.builtIns {
            if !profiles.contains(where: { $0.id == builtIn.id || ($0.isBuiltIn && $0.name == builtIn.name) }) {
                profiles.append(builtIn)
            }
        }
        normalizeProfileCount()

        if persistenceEnabled,
           let raw = preferences.string(forKey: "selectedFanProfileID"),
           let id = UUID(uuidString: raw),
           profiles.contains(where: { $0.id == id }) {
            let selected = profiles.first(where: { $0.id == id })
            // Previously selected adaptive profiles are folded into the one
            // Intelligent controller. Fixed RPM profiles remain untouched.
            selectedProfileID = selected?.isBuiltIn == true && selected?.fixedSpeedRPM == nil
                ? FanControlProfile.unifiedIntelligent.id
                : id
        } else {
            selectedProfileID = FanControlProfile.unifiedIntelligent.id
        }

        self.autoPowerSwitchEnabled = persistenceEnabled && preferences.bool(forKey: "autoPowerSwitchEnabled")
        if persistenceEnabled, let acRaw = preferences.string(forKey: "acProfileID"),
           let acUUID = UUID(uuidString: acRaw),
           profiles.contains(where: { $0.id == acUUID }) {
            self.acProfileID = acUUID
        } else {
            self.acProfileID = profiles.first(where: { $0.isBuiltIn && $0.name == "Rendimiento" })?.id ?? FanControlProfile.unifiedIntelligent.id
        }
        if persistenceEnabled, let batRaw = preferences.string(forKey: "batteryProfileID"),
           let batUUID = UUID(uuidString: batRaw),
           profiles.contains(where: { $0.id == batUUID }) {
            self.batteryProfileID = batUUID
        } else {
            self.batteryProfileID = profiles.first(where: { $0.isBuiltIn && $0.name == "Silencioso" })?.id ?? FanControlProfile.unifiedIntelligent.id
        }

        isLoading = false
        save()
    }

    var selectedProfile: FanControlProfile? {
        guard let selectedProfileID else { return profiles.first }
        return profiles.first(where: { $0.id == selectedProfileID }) ?? profiles.first
    }

    var adaptiveProfiles: [FanControlProfile] {
        profiles.filter {
            $0.fixedSpeedRPM == nil &&
                ($0.id == FanControlProfile.unifiedIntelligent.id || !$0.isBuiltIn)
        }
    }

    var fixedSpeedProfiles: [FanControlProfile] {
        profiles.filter { $0.fixedSpeedRPM != nil }
    }

    var canCreateProfile: Bool {
        profiles.count < Self.maximumProfileCount
    }

    @discardableResult
    func selectAdaptiveProfileIfNeeded() -> FanControlProfile? {
        if let selectedProfile, selectedProfile.fixedSpeedRPM == nil {
            return selectedProfile
        }

        let fallback = adaptiveProfiles.first
        selectedProfileID = fallback?.id
        return fallback
    }

    func targetFraction(sensors: [TemperatureSensor], compositeTemperature: Double) -> Double? {
        selectedProfile?.targetFraction(
            sensors: sensors,
            compositeTemperature: compositeTemperature
        )
    }

    @discardableResult
    func addCustomProfile(copying source: FanControlProfile? = nil, selectOnCreate: Bool = true) -> FanControlProfile? {
        guard canCreateProfile else { return nil }
        var profile = source ?? selectedProfile ?? FanControlProfile.builtIns[1]
        profile.id = UUID()
        profile.name = uniqueName(base: "Perfil personalizado")
        profile.isBuiltIn = false
        for index in profile.rules.indices {
            profile.rules[index].id = UUID()
            for point in profile.rules[index].curve.indices {
                profile.rules[index].curve[point].id = UUID()
            }
        }
        profiles.append(profile)
        if selectOnCreate { selectedProfileID = profile.id }
        save()
        return profile
    }

    @discardableResult
    func addFixedSpeedProfile(name: String, rpm: Int, selectOnCreate: Bool = true) -> FanControlProfile? {
        guard canCreateProfile else { return nil }
        let cleanName = uniqueName(base: name.isEmpty ? "Perfil \(rpm) RPM" : name)
        let profile = FanControlProfile(
            id: UUID(),
            name: cleanName,
            rules: [],
            minimumFraction: 0.1,
            maximumFraction: 1.0,
            isBuiltIn: false,
            fixedSpeedRPM: max(800, min(7500, rpm))
        )
        profiles.append(profile)
        if selectOnCreate { selectedProfileID = profile.id }
        save()
        return profile
    }

    @discardableResult
    func addLinearTwoPointProfile(
        name: String,
        source: SensorRuleSource = .hottest,
        sourceID: String? = nil,
        minTemp: Double = 45.0,
        maxTemp: Double = 80.0,
        interpolationMode: CurveInterpolationMode = .linear,
        selectOnCreate: Bool = true
    ) -> FanControlProfile? {
        guard canCreateProfile else { return nil }
        let safeMin = Self.finiteClamped(minTemp, fallback: 45, range: 25...95)
        let safeMax = Self.finiteClamped(maxTemp, fallback: max(80, safeMin + 5), range: (safeMin + 5)...105)
        let defaultName = "Curva \(Int(safeMin))°-\(Int(safeMax))°C"
        let cleanName = uniqueName(base: name.trimmingCharacters(in: .whitespaces).isEmpty ? defaultName : name)

        let ruleName: String
        switch source {
        case .hottest: ruleName = "Sensor más caliente"
        case .composite: ruleName = "Temperatura compuesta"
        case .category: ruleName = sourceID ?? "Categoría"
        case .sensor: ruleName = sourceID ?? "Sensor"
        }

        let rule = SensorFanRule(
            name: ruleName,
            source: source,
            sourceID: sourceID,
            isEnabled: true,
            curve: [
                ThermalCurvePoint(temperature: safeMin, fanFraction: 0.0),
                ThermalCurvePoint(temperature: safeMax, fanFraction: 1.0)
            ],
            interpolationMode: interpolationMode
        )

        let profile = FanControlProfile(
            id: UUID(),
            name: cleanName,
            rules: [rule],
            minimumFraction: 0.0,
            maximumFraction: 1.0,
            isBuiltIn: false,
            fixedSpeedRPM: nil
        )

        let sanitizedProfile = Self.sanitized(profile)
        profiles.append(sanitizedProfile)
        if selectOnCreate { selectedProfileID = profile.id }
        save()
        return sanitizedProfile
    }

    func applyPowerSourceProfile(isOnBattery: Bool) -> FanControlProfile? {
        guard let profile = powerSourceProfile(isOnBattery: isOnBattery) else { return nil }
        selectedProfileID = profile.id
        return profile
    }

    /// Resolve without publishing a selection before fan-control preflight.
    func powerSourceProfile(isOnBattery: Bool) -> FanControlProfile? {
        guard autoPowerSwitchEnabled else { return nil }
        let targetID = isOnBattery ? batteryProfileID : acProfileID
        guard let targetID, let profile = profiles.first(where: { $0.id == targetID }) else {
            let fallbackName = isOnBattery ? "Silencioso" : "Rendimiento"
            if let fallback = profiles.first(where: { $0.isBuiltIn && $0.name == fallbackName }) {
                return fallback
            }
            return nil
        }
        return profile
    }

    func update(_ profile: FanControlProfile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index] = Self.sanitized(profile)
        save()
    }

    func delete(_ profile: FanControlProfile) {
        guard !profile.isBuiltIn, profiles.count > 1 else { return }
        profiles.removeAll { $0.id == profile.id }
        if selectedProfileID == profile.id {
            selectedProfileID = FanControlProfile.unifiedIntelligent.id
        }
        if acProfileID == profile.id {
            acProfileID = nil
        }
        if batteryProfileID == profile.id {
            batteryProfileID = nil
        }
        save()
    }

    private static func sanitized(_ profile: FanControlProfile) -> FanControlProfile {
        var result = profile
        result.name = Self.sanitizedProfileName(profile.name)
        result.minimumFraction = finiteClamped(
            result.minimumFraction,
            fallback: 0,
            range: 0...1
        )
        result.maximumFraction = finiteClamped(
            result.maximumFraction,
            fallback: 1,
            range: result.minimumFraction...1
        )
        if let fixedSpeed = result.fixedSpeedRPM {
            result.fixedSpeedRPM = min(max(fixedSpeed, 800), 7500)
        }
        result.rules = Array(result.rules.prefix(maximumRulesPerProfile))
        for ruleIndex in result.rules.indices {
            result.rules[ruleIndex].name = String(result.rules[ruleIndex].name.prefix(80))
            result.rules[ruleIndex].sourceID = result.rules[ruleIndex].sourceID.map { String($0.prefix(64)) }
            result.rules[ruleIndex].curve = result.rules[ruleIndex].curve
                .prefix(maximumPointsPerRule)
                .map { point in
                    var sanitizedPoint = point
                    sanitizedPoint.temperature = finiteClamped(
                        point.temperature,
                        fallback: 50,
                        range: 20...105
                    )
                    sanitizedPoint.fanFraction = finiteClamped(
                        point.fanFraction,
                        fallback: 0,
                        range: 0...1
                    )
                    return sanitizedPoint
                }
                .sorted { $0.temperature < $1.temperature }
        }
        return result
    }

    private func normalizeProfileCount() {
        guard profiles.count > Self.maximumProfileCount else { return }
        let builtIns = profiles.filter(\.isBuiltIn)
        let custom = profiles.filter { !$0.isBuiltIn }
        let customCapacity = max(0, Self.maximumProfileCount - builtIns.count)
        profiles = builtIns + Array(custom.prefix(customCapacity))
    }

    private static func finiteClamped(
        _ value: Double,
        fallback: Double,
        range: ClosedRange<Double>
    ) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    private func uniqueName(base: String) -> String {
        let boundedBase = Self.sanitizedProfileName(base)
        var candidate = boundedBase
        var suffix = 2
        while profiles.contains(where: { $0.name == candidate }) {
            let marker = " \(suffix)"
            candidate = String(boundedBase.prefix(max(1, 60 - marker.count))) + marker
            suffix += 1
        }
        return candidate
    }

    private static func sanitizedProfileName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let bounded = String(String.UnicodeScalarView(trimmed.unicodeScalars.prefix(240)))
        let result = String(bounded.prefix(60))
        return result.isEmpty ? "Perfil" : result
    }

    private func save() {
        guard persistenceEnabled else { return }
        let currentProfiles = profiles
        let targetURL = saveURL
        Self.saveGeneration &+= 1
        let generation = Self.saveGeneration
        pendingSaveTask = Task {
            await Self.persistenceWriter.save(
                profiles: currentProfiles,
                to: targetURL,
                generation: generation
            )
        }
    }

    /// Waits for the latest snapshot queued at the time of the call.
    func flushPendingSave() async {
        await pendingSaveTask?.value
    }

    private static func loadValidatedProfiles(from url: URL) -> [FanControlProfile]? {
        (try? CoolingProfilePersistencePolicy.readValidatedSnapshot(from: url))?.profiles
    }

    private static func quarantineCorruptFile(at url: URL) {
        let stamp = Int(Date().timeIntervalSince1970)
        let quarantine = url.deletingPathExtension()
            .appendingPathExtension("corrupt-\(stamp).json")
        do {
            try FileManager.default.moveItem(at: url, to: quarantine)
            AppLogger.monitor.error("Quarantined an invalid fan profile file")
        } catch {
            AppLogger.monitor.error("Could not quarantine invalid fan profiles: \(error.localizedDescription, privacy: .private)")
        }
    }
}

enum AppDataLocations {
    static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("VentiladorMacOS", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        return directory
    }

    /// Removes credentials left by the pre-XPC helper architecture. Current
    /// releases never read these files and do not use Keychain or shared tokens.
    static func removeLegacyHelperArtifacts() {
        let directory = applicationSupportDirectory
        for name in [".helper-auth-v2.token", ".helper-auth.token"] {
            let url = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

extension JSONEncoder {
    fileprivate static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
