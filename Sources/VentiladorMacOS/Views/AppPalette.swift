import AppKit
import SwiftUI

// MARK: - App Theme Colors

enum AppThemeColor: String, CaseIterable, Identifiable, Sendable {
    case blue = "blue"
    case red = "red"
    case pink = "pink"
    case yellow = "yellow"
    case graphite = "graphite"
    case system = "system"

    var id: String { rawValue }

    /// Old releases exposed three neighboring reds. Preserve the selection's
    /// intent while presenting a single red and a distinct pink in version 8.
    static func resolved(storedValue: String?) -> Self {
        switch storedValue {
        case "tomato": return .red
        case "burgundy": return .pink
        default: return storedValue.flatMap(Self.init(rawValue:)) ?? .blue
        }
    }

    var accent: Color { AppPalette.accent(for: self) }
    var accentFill: Color { AppPalette.accentFill(for: self) }
    var subtleFill: Color { AppPalette.subtleFill(for: self) }
    var glow: Color { AppPalette.glow(for: self) }

    var displayName: String {
        switch self {
        case .blue: return "Azul Ventilador (Predeterminado)".localized
        case .red: return "Rojo".localized
        case .yellow: return "Amarillo".localized
        case .graphite: return "Negro / Grafito".localized
        case .pink: return "Rosa".localized
        case .system: return "Adaptativo al sistema".localized
        }
    }

    var swatchColor: Color {
        switch self {
        case .blue: return Color(red: 0x23 / 255.0, green: 0x39 / 255.0, blue: 0xC0 / 255.0)
        case .red: return Color(red: 0xD7 / 255.0, green: 0x00 / 255.0, blue: 0x15 / 255.0)
        case .yellow: return Color(red: 0xF5 / 255.0, green: 0xA6 / 255.0, blue: 0x23 / 255.0)
        case .graphite: return Color(red: 0x2C / 255.0, green: 0x2C / 255.0, blue: 0x2E / 255.0)
        case .pink: return Color(red: 0xE3 / 255.0, green: 0x4A / 255.0, blue: 0x9B / 255.0)
        case .system: return Color(nsColor: .controlAccentColor)
        }
    }
}

/// A shared neutral foundation for every theme. Component identity comes from
/// labels and symbols; accent is for interaction, signal colors for real state.
enum AppPalette {
    static let canvas = adaptive("Canvas", light: 0xF1F3F6, dark: 0x14161B)
    static let surface = adaptive("Surface", light: 0xFFFFFF, dark: 0x1E2128)
    static let insetSurface = adaptive("InsetSurface", light: 0xF5F6F8, dark: 0x272B34)

    static let secondaryText = adaptive(
        "SecondaryText", light: 0x535B68, dark: 0xB5BBC7,
        highContrastLight: 0x353B45, highContrastDark: 0xDADEE6
    )
    static let chartSecondary = adaptive(
        "ChartSecondary", light: 0x626D7E, dark: 0xAAB4C5,
        highContrastLight: 0x414C5D, highContrastDark: 0xD1DAE8
    )

    // Text signals are deliberately darker than the system indicator colors in
    // light appearance. They retain at least 4.5:1 on a same-color 18% badge tint.
    static let coolText = adaptive(
        "CoolText", light: 0x005A9C, dark: 0x74C7F2,
        highContrastLight: 0x004478, highContrastDark: 0xB3E5FF
    )
    static let successText = adaptive(
        "SuccessText", light: 0x146C2E, dark: 0x70D88C,
        highContrastLight: 0x0C5122, highContrastDark: 0xA3F4B6
    )
    static let amberText = adaptive(
        "AmberText", light: 0x7A5600, dark: 0xFFD166,
        highContrastLight: 0x5E4000, highContrastDark: 0xFFE3A3
    )
    static let warningText = adaptive(
        "WarningText", light: 0x8F4200, dark: 0xFFB36B,
        highContrastLight: 0x6B3000, highContrastDark: 0xFFD1A8
    )
    static let dangerText = adaptive(
        "DangerText", light: 0xAD2117, dark: 0xFF9E9E,
        highContrastLight: 0x8C1710, highContrastDark: 0xFFBCBC
    )
    static let criticalText = adaptive(
        "CriticalText", light: 0x7C2E9A, dark: 0xDCA7FF,
        highContrastLight: 0x5D167C, highContrastDark: 0xECD1FF
    )

    // MARK: - Dynamic Theme and Accents

    static var selectedTheme: AppThemeColor {
        get {
            AppThemeColor.resolved(storedValue: UserDefaults.standard.string(forKey: "appThemeColor"))
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "appThemeColor")
        }
    }

    static var accent: Color {
        resolveAccent(for: selectedTheme, isFill: false)
    }

    static var accentFill: Color {
        resolveAccent(for: selectedTheme, isFill: true)
    }

    static var currentThemeGlow: Color {
        resolveGlow(for: selectedTheme)
    }

    static func accent(for theme: AppThemeColor) -> Color {
        resolveAccent(for: theme, isFill: false)
    }

    static func accentFill(for theme: AppThemeColor) -> Color {
        resolveAccent(for: theme, isFill: true)
    }

    static func glow(for theme: AppThemeColor) -> Color {
        resolveGlow(for: theme)
    }

    /// Opaque low-emphasis tint, so nested controls use the same surface in
    /// reduced transparency and over materials, without stacking alpha layers.
    static func subtleFill(for theme: AppThemeColor) -> Color {
        Color(nsColor: NSColor(name: NSColor.Name("Ventilador.Subtle.\(theme.rawValue)")) { appearance in
            var accent = NSColor.black
            var surface = NSColor.white
            appearance.performAsCurrentDrawingAppearance {
                accent = NSColor(theme.accent).usingColorSpace(.sRGB) ?? .black
                surface = NSColor(AppPalette.surface).usingColorSpace(.sRGB) ?? .white
            }
            let fraction = isDark(appearance) ? 0.12 : 0.07
            return surface.blended(withFraction: fraction, of: accent) ?? surface
        })
    }

    static let separator = adaptive(
        "Separator", light: 0xD8DDE5, dark: 0x414753,
        highContrastLight: 0x6E6E73, highContrastDark: 0x86868B
    )

    private static func resolveAccent(for theme: AppThemeColor, isFill: Bool) -> Color {
        switch theme {
        case .blue:
            return isFill
                ? adaptive("AccentFill.Blue", light: 0x2339C0, dark: 0x2339C0, highContrastLight: 0x182A94, highContrastDark: 0x182A94)
                : adaptive("Accent.Blue", light: 0x2339C0, dark: 0xA8B6FF, highContrastLight: 0x182A94, highContrastDark: 0xC2CBFF)
        case .red:
            return isFill
                ? adaptive("AccentFill.Red", light: 0xD70015, dark: 0xD70015, highContrastLight: 0xB00020, highContrastDark: 0xB00020)
                : adaptive("Accent.Red", light: 0xD70015, dark: 0xFF6961, highContrastLight: 0xB00020, highContrastDark: 0xFF857D)
        case .yellow:
            return isFill
                ? adaptive("AccentFill.Yellow", light: 0x886000, dark: 0x886000, highContrastLight: 0x6C4C00, highContrastDark: 0x6C4C00)
                : adaptive("Accent.Yellow", light: 0x7A5500, dark: 0xFFD60A, highContrastLight: 0x5E4000, highContrastDark: 0xFFE043)
        case .graphite:
            return isFill
                ? adaptive("AccentFill.Graphite", light: 0x2C2C2E, dark: 0x48484A, highContrastLight: 0x1C1C1E, highContrastDark: 0x636366)
                : adaptive("Accent.Graphite", light: 0x2C2C2E, dark: 0xD1D1D6, highContrastLight: 0x1C1C1E, highContrastDark: 0xFFFFFF)
        case .pink:
            return isFill
                ? adaptive("AccentFill.Pink", light: 0xAC145E, dark: 0xAC145E, highContrastLight: 0x850747, highContrastDark: 0x850747)
                : adaptive("Accent.Pink", light: 0xA80F5E, dark: 0xFFB2D9, highContrastLight: 0x850747, highContrastDark: 0xFFD2EB)
        case .system:
            return accessibleSystemAccent(isFill: isFill)
        }
    }

    private static func resolveGlow(for theme: AppThemeColor) -> Color {
        switch theme {
        case .blue: return adaptive("Glow.Blue", light: 0x2339C0, dark: 0x2339C0)
        case .red: return adaptive("Glow.Red", light: 0xD70015, dark: 0xD70015)
        case .yellow: return adaptive("Glow.Yellow", light: 0xD49B00, dark: 0xD49B00)
        case .graphite: return adaptive("Glow.Graphite", light: 0x3A3A3C, dark: 0x3A3A3C)
        case .pink: return adaptive("Glow.Pink", light: 0xCE3D89, dark: 0xCE3D89)
        case .system: return Color(nsColor: .controlAccentColor)
        }
    }

    /// Preserve a signal's meaning while giving small labels enough contrast.
    /// Indicators and chart strokes continue to use their original colors.
    static func textColor(for signal: Color) -> Color {
        switch signal {
        case .green, .mint: successText
        case .yellow, SensorVisualPolicy.warningColor, SensorVisualPolicy.amberColor: amberText
        case .orange: warningText
        case .red: dangerText
        case .purple: criticalText
        case .blue, .cyan, .teal: coolText
        case .gray, .secondary: secondaryText
        default: signal
        }
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        let match = appearance.bestMatch(from: [.aqua, .darkAqua,
                                              .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
        return match == .darkAqua || match == .accessibilityHighContrastDarkAqua
    }

    /// Preserve the system accent's hue while keeping small control labels
    /// readable, including when the system accent is yellow or another light hue.
    private static func accessibleSystemAccent(isFill: Bool) -> Color {
        Color(nsColor: NSColor(name: NSColor.Name("Ventilador.SystemAccent.\(isFill)")) { appearance in
            var base = NSColor.systemBlue
            var background = NSColor.white
            appearance.performAsCurrentDrawingAppearance {
                base = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
                if !isFill { background = NSColor(AppPalette.insetSurface).usingColorSpace(.sRGB) ?? .white }
            }
            let edge: NSColor = isFill || !isDark(appearance) ? .black : .white
            for step in 0...100 {
                let candidate = base.blended(withFraction: Double(step) / 100, of: edge) ?? base
                // Keep margin for the tinted selected/hover surface as well.
                if contrastRatio(candidate, background) >= 5.4 { return candidate }
            }
            return edge
        })
    }

    static func contrastRatio(_ first: NSColor, _ second: NSColor) -> Double {
        func luminance(_ color: NSColor) -> Double {
            guard let rgb = color.usingColorSpace(.sRGB) else { return 0 }
            func linear(_ value: Double) -> Double {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }
        let firstValue = luminance(first)
        let secondValue = luminance(second)
        return (max(firstValue, secondValue) + 0.05) / (min(firstValue, secondValue) + 0.05)
    }

    private static func adaptive(
        _ name: String,
        light: UInt32,
        dark: UInt32,
        highContrastLight: UInt32? = nil,
        highContrastDark: UInt32? = nil
    ) -> Color {
        Color(nsColor: NSColor(name: NSColor.Name("Ventilador.\(name)")) { appearance in
            // AppKit can resolve an accessibility appearance to its Aqua base
            // before invoking this provider, so also read the system preference.
            let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let match = appearance.bestMatch(from: [
                .aqua, .darkAqua,
                .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua
            ])
            let hex: UInt32
            switch match {
            case .accessibilityHighContrastAqua: hex = highContrastLight ?? light
            case .accessibilityHighContrastDarkAqua: hex = highContrastDark ?? dark
            case .darkAqua: hex = increasedContrast ? (highContrastDark ?? dark) : dark
            default: hex = increasedContrast ? (highContrastLight ?? light) : light
            }
            return NSColor(
                srgbRed: Double((hex >> 16) & 0xFF) / 255,
                green: Double((hex >> 8) & 0xFF) / 255,
                blue: Double(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

private struct AppThemeColorKey: EnvironmentKey {
    static let defaultValue = AppThemeColor.blue
}

extension EnvironmentValues {
    var appTheme: AppThemeColor {
        get { self[AppThemeColorKey.self] }
        set { self[AppThemeColorKey.self] = newValue }
    }
}

/// Propagate preference changes through SwiftUI instead of relying on a
/// non-observable UserDefaults read while individual controls are rendered.
private struct AppThemeModifier: ViewModifier {
    @AppStorage("appThemeColor") private var storedTheme = AppThemeColor.blue.rawValue
    @ObservedObject private var language = LanguageManager.shared

    func body(content: Content) -> some View {
        let theme = AppThemeColor.resolved(storedValue: storedTheme)
        content
            .environment(\.appTheme, theme)
            .environment(\.locale, Locale(identifier: language.currentLanguage.localeIdentifier))
            .tint(theme.accent)
    }
}

extension View {
    func appTheme() -> some View {
        modifier(AppThemeModifier())
    }
}
