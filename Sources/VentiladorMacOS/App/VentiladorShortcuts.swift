import AppIntents
import Foundation

enum FanAutomationAction: String, AppEnum, Sendable {
    case automatic
    case intelligent
    case silent
    case balanced
    case maximum

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Modo de ventilación")
    static let caseDisplayRepresentations: [FanAutomationAction: DisplayRepresentation] = [
        .automatic: "Automático",
        .intelligent: "Inteligente",
        .silent: "Silencioso",
        .balanced: "Equilibrado",
        .maximum: "Máximo"
    ]
}

enum FanAutomationBridge {
    static let pendingActionKey = "pendingShortcutFanAction"
}

struct SetFanAutomationIntent: AppIntent {
    static let title: LocalizedStringResource = "Cambiar modo de Ventilador"
    static let description = IntentDescription(
        "Cambia de forma segura el modo o perfil de ventilación. Requiere que el control ya esté autorizado."
    )
    static let openAppWhenRun = false

    @Parameter(title: "Modo")
    var action: FanAutomationAction

    func perform() async throws -> some IntentResult & ProvidesDialog {
        UserDefaults.standard.set(action.rawValue, forKey: FanAutomationBridge.pendingActionKey)
        return .result(dialog: "Ventilador aplicará el modo \(action.localizedName).")
    }
}

extension FanAutomationAction {
    var localizedName: String {
        switch self {
        case .automatic: "Automático"
        case .intelligent: "Inteligente"
        case .silent: "Silencioso"
        case .balanced: "Equilibrado"
        case .maximum: "Máximo"
        }
    }
}

struct VentiladorShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SetFanAutomationIntent(),
            phrases: [
                "Pon \(\.$action) en \(.applicationName)",
                "Cambia \(.applicationName) a \(\.$action)"
            ],
            shortTitle: "Cambiar ventiladores",
            systemImageName: "fan"
        )
    }
}
