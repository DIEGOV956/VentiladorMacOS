import Foundation

enum SettingsPreferenceMigration {
    static func normalizedPollingInterval(_ interval: Double) -> Double {
        guard interval.isFinite else { return PollingPolicy.defaultInterval }
        return min(
            max(interval, PollingPolicy.allowedForegroundInterval.lowerBound),
            PollingPolicy.allowedForegroundInterval.upperBound)
    }

    /// Canonicalize presentation preferences without touching fan modes,
    /// authorization or any learned observations.
    static func apply(defaults: UserDefaults = .standard) {
        if let storedTheme = defaults.string(forKey: "appThemeColor") {
            let theme = AppThemeColor.resolved(storedValue: storedTheme)
            if storedTheme != theme.rawValue { defaults.set(theme.rawValue, forKey: "appThemeColor") }
        }
        if defaults.bool(forKey: "menuBarDualDisplay") {
            defaults.set(true, forKey: "showMenuBarTemp")
            defaults.set(true, forKey: "showMenuBarFanSpeed")
            defaults.set(false, forKey: "menuBarDualDisplay")
        }
        if let interval = defaults.object(forKey: "pollingInterval") as? Double {
            let normalized = normalizedPollingInterval(interval)
            if interval != normalized { defaults.set(normalized, forKey: "pollingInterval") }
        }
    }
}
