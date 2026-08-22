import Foundation
import Combine

@MainActor
final class CoolingProfileStore: ObservableObject {
    static let shared = CoolingProfileStore()

    @Published private(set) var profiles: [FanControlProfile] = []
    @Published var selectedProfileID: UUID? {
        didSet {
            guard !isLoading else { return }
            UserDefaults.standard.set(selectedProfileID?.uuidString, forKey: "selectedFanProfileID")
        }
    }

    private var isLoading = true
    private static let maximumProfileFileSize = 1_000_000
    private static let maximumProfileCount = 100
    private static let maximumRulesPerProfile = 32
    private static let maximumPointsPerRule = 64

    private var saveURL: URL {
        AppDataLocations.applicationSupportDirectory
            .appendingPathComponent("fan_profiles.json")
    }

    init() {
        let url = saveURL
        if let saved = Self.loadValidatedProfiles(from: url) {
            profiles = saved.map(Self.sanitized)
        } else if let backup = Self.loadValidatedProfiles(from: url.appendingPathExtension("backup")) {
            if FileManager.default.fileExists(atPath: url.path) {
                Self.quarantineCorruptFile(at: url)
            }
            profiles = backup.map(Self.sanitized)
        } else {
            if FileManager.default.fileExists(atPath: url.path) {
                Self.quarantineCorruptFile(at: url)
            }
            profiles = FanControlProfile.builtIns
        }

        // Asegurar que todos los perfiles integrados (incluyendo Gamer) estén presentes
        for builtIn in FanControlProfile.builtIns {
            if !profiles.contains(where: { $0.name == builtIn.name }) {
                profiles.append(builtIn)
            }
        }

        if let raw = UserDefaults.standard.string(forKey: "selectedFanProfileID"),
           let id = UUID(uuidString: raw),
           profiles.contains(where: { $0.id == id }) {
            selectedProfileID = id
        } else {
            selectedProfileID = profiles.first(where: { $0.name == "Equilibrado" })?.id ?? profiles.first?.id
        }
        isLoading = false
        save()
    }

    var selectedProfile: FanControlProfile? {
        guard let selectedProfileID else { return profiles.first }
        return profiles.first(where: { $0.id == selectedProfileID }) ?? profiles.first
    }

    var adaptiveProfiles: [FanControlProfile] {
        profiles.filter { $0.fixedSpeedRPM == nil }
    }

    var fixedSpeedProfiles: [FanControlProfile] {
        profiles.filter { $0.fixedSpeedRPM != nil }
    }

    @discardableResult
    func selectAdaptiveProfileIfNeeded() -> FanControlProfile? {
        if let selectedProfile, selectedProfile.fixedSpeedRPM == nil {
            return selectedProfile
        }

        let fallback = adaptiveProfiles.first(where: { $0.name == "Equilibrado" })
            ?? adaptiveProfiles.first
        selectedProfileID = fallback?.id
        return fallback
    }

    func targetFraction(sensors: [TemperatureSensor], compositeTemperature: Double) -> Double? {
        selectedProfile?.targetFraction(
            sensors: sensors,
            compositeTemperature: compositeTemperature
        )
    }

    func addCustomProfile() {
        var profile = selectedProfile ?? FanControlProfile.builtIns[1]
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
        selectedProfileID = profile.id
        save()
    }

    @discardableResult
    func addFixedSpeedProfile(name: String, rpm: Int) -> FanControlProfile {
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
        selectedProfileID = profile.id
        save()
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
            selectedProfileID = profiles.first(where: { $0.name == "Equilibrado" })?.id ?? profiles.first?.id
        }
        save()
    }

    private static func sanitized(_ profile: FanControlProfile) -> FanControlProfile {
        var result = profile
        result.name = String(profile.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        if result.name.isEmpty { result.name = "Perfil" }
        result.minimumFraction = min(max(result.minimumFraction, 0), 1)
        result.maximumFraction = min(max(result.maximumFraction, result.minimumFraction), 1)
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
                    sanitizedPoint.temperature = min(max(point.temperature, 20), 105)
                    sanitizedPoint.fanFraction = min(max(point.fanFraction, 0), 1)
                    return sanitizedPoint
                }
                .sorted { $0.temperature < $1.temperature }
        }
        return result
    }

    private func uniqueName(base: String) -> String {
        var candidate = base
        var suffix = 2
        while profiles.contains(where: { $0.name == candidate }) {
            candidate = "\(base) \(suffix)"
            suffix += 1
        }
        return candidate
    }

    private func save() {
        let currentProfiles = profiles
        let targetURL = saveURL
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder.pretty.encode(currentProfiles) else { return }
            do {
                let backupURL = targetURL.appendingPathExtension("backup")
                if FileManager.default.fileExists(atPath: targetURL.path) {
                    try? FileManager.default.removeItem(at: backupURL)
                    try? FileManager.default.copyItem(at: targetURL, to: backupURL)
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
                }
                // Atomic replacement plus owner-only permissions is the portable
                // macOS protection model. The iOS data-protection option can make
                // replacement files fail with EPERM on macOS 26 temporary storage.
                try data.write(to: targetURL, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
            } catch {
                AppLogger.monitor.error("Could not persist fan profiles: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func loadValidatedProfiles(from url: URL) -> [FanControlProfile]? {
        guard FileManager.default.fileExists(atPath: url.path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              size.intValue > 0,
              size.intValue <= maximumProfileFileSize,
              let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([FanControlProfile].self, from: data),
              !saved.isEmpty,
              saved.count <= maximumProfileCount,
              saved.allSatisfy({ profile in
                  profile.rules.count <= maximumRulesPerProfile &&
                      profile.rules.allSatisfy { $0.curve.count <= maximumPointsPerRule }
              }) else {
            return nil
        }
        return saved
    }

    private static func quarantineCorruptFile(at url: URL) {
        let stamp = Int(Date().timeIntervalSince1970)
        let quarantine = url.deletingPathExtension()
            .appendingPathExtension("corrupt-\(stamp).json")
        do {
            try FileManager.default.moveItem(at: url, to: quarantine)
            AppLogger.monitor.error("Quarantined an invalid fan profile file")
        } catch {
            AppLogger.monitor.error("Could not quarantine invalid fan profiles: \(error.localizedDescription, privacy: .public)")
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
