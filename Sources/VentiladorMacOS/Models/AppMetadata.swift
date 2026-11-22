import Foundation

/// Single source of truth for version information shown in diagnostics,
/// learning exports, and support packages.
enum AppMetadata {
    static let fallbackVersion = "8.6.0"
    static let fallbackBuild = "860"

    static var version: String {
        bundleValue(forKey: "CFBundleShortVersionString") ?? fallbackVersion
    }

    static var build: String {
        bundleValue(forKey: "CFBundleVersion") ?? fallbackBuild
    }

    private static func bundleValue(forKey key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else {
            return nil
        }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }
}
