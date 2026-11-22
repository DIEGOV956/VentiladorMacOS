import AppIntents
import Foundation

/// The same intent identity is linked into the app and WidgetKit extension.
/// macOS executes it in the main app without presenting a user window.
public enum NativeFanMode: String, AppEnum, Sendable {
    case automatic
    case intelligent

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Modo de ventilación")
    public static let caseDisplayRepresentations: [NativeFanMode: DisplayRepresentation] = [
        .automatic: "Automático",
        .intelligent: "Inteligente",
    ]
}

public enum NativeFanRequestStore {
    public static let mainApplicationIdentifier = "com.teamstat.VentiladorMacOS"
    public static let pendingActionKey = "pendingShortcutFanAction"
    public static let pendingProfileIDKey = "pendingShortcutFanProfileID"
    public static let pendingIssuedAtKey = "pendingShortcutIssuedAt"
    public static let didEnqueueNotification = Notification.Name("VentiladorNativeFanRequestDidEnqueue")

    public static func isMainApplication(bundleIdentifier: String?) -> Bool {
        bundleIdentifier == mainApplicationIdentifier
    }

    /// Stores a bounded-lifetime request only. The existing app controller
    /// checks agreement, authorization, signal freshness and physical limits.
    public static func enqueue(
        mode: NativeFanMode,
        defaults: UserDefaults = .standard,
        now: Date = Date(),
        notificationCenter: NotificationCenter = .default
    ) {
        defaults.removeObject(forKey: pendingProfileIDKey)
        defaults.set(mode.rawValue, forKey: pendingActionKey)
        defaults.set(now, forKey: pendingIssuedAtKey)
        notificationCenter.post(name: didEnqueueNotification, object: nil)
    }
}

public struct SetNativeFanModeIntent: AppIntent {
    public static let title: LocalizedStringResource = "Cambiar modo sin abrir el panel"
    public static let description = IntentDescription(
        "Solicita Automático o Inteligente en la app autorizada, sin abrir ventanas."
    )
    public static var supportedModes: IntentModes { .background }
    public static var allowedExecutionTargets: IntentExecutionTargets { .main }
    public static var isDiscoverable: Bool { false }

    @Parameter(title: "Modo") public var mode: NativeFanMode

    public init() {}
    public init(mode: NativeFanMode) { self.mode = mode }

    public static var parameterSummary: some ParameterSummary {
        Summary("Solicitar modo \(\.$mode)")
    }

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        // Defense in depth if runtime target routing is unavailable or wrong:
        // never write a pending request from the WidgetKit process itself.
        guard NativeFanRequestStore.isMainApplication(bundleIdentifier: Bundle.main.bundleIdentifier) else {
            throw NativeFanIntentError.mainApplicationRequired
        }
        NativeFanRequestStore.enqueue(mode: mode)
        return .result(dialog: "Cambio solicitado. Ventilador comprobará la autorización y sus límites.")
    }
}

public enum NativeFanIntentError: Error, LocalizedError {
    case mainApplicationRequired

    public var errorDescription: String? {
        "El cambio debe ejecutarse en la app Ventilador. Abre la app desde la barra de menús y vuelve a intentarlo."
    }
}

public struct VentiladorAutomationIntentsPackage: AppIntentsPackage {}
