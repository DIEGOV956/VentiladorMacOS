import AppIntents
import CoreSpotlight
import Foundation
import UniformTypeIdentifiers
import VentiladorAutomationCore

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
    static let pendingActionKey = NativeFanRequestStore.pendingActionKey
    static let pendingProfileIDKey = NativeFanRequestStore.pendingProfileIDKey
    static let thermalStatusSnapshotKey = "shortcutThermalStatusSnapshot"
    static let pendingIssuedAtKey = NativeFanRequestStore.pendingIssuedAtKey
    static let reviewedRequestIDsKey = "reviewedAutomationRequestIDs"

    static func enqueue(action: FanAutomationAction, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: pendingProfileIDKey)
        defaults.set(action.rawValue, forKey: pendingActionKey)
        defaults.set(Date(), forKey: pendingIssuedAtKey)
        NotificationCenter.default.post(name: NativeFanRequestStore.didEnqueueNotification, object: nil)
    }

    static func enqueue(profileID: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: pendingActionKey)
        defaults.set(profileID.uuidString, forKey: pendingProfileIDKey)
        defaults.set(Date(), forKey: pendingIssuedAtKey)
        NotificationCenter.default.post(name: NativeFanRequestStore.didEnqueueNotification, object: nil)
    }

    /// A custom URL is untrusted input, even when it contains a fresh UUID.
    /// Return a review request for the app's confirmation sheet; never enqueue
    /// an executable action from a URL. Native App Intents use enqueue directly.
    static func reviewRequest(
        url: URL, defaults: UserDefaults = .standard, now: Date = Date()
    ) -> AutomationCommand? {
        guard let request = AutomationCommand.parse(url, now: now) else { return nil }
        var seen = defaults.stringArray(forKey: reviewedRequestIDsKey) ?? []
        guard !seen.contains(request.requestID.uuidString) else { return nil }
        seen.append(request.requestID.uuidString)
        defaults.set(Array(seen.suffix(128)), forKey: reviewedRequestIDsKey)
        return request
    }

    @discardableResult
    static func discardExpiredRequest(defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        let hasPending = defaults.object(forKey: pendingActionKey) != nil ||
            defaults.object(forKey: pendingProfileIDKey) != nil
        guard hasPending else { return false }
        if let issuedAt = defaults.object(forKey: pendingIssuedAtKey) as? Date {
            let age = now.timeIntervalSince(issuedAt)
            if age.isFinite, (0...60).contains(age) { return false }
        }
        // Legacy or malformed requests carry no evidence of a recent action.
        // Starting a new app version must not replay them hours or days later.
        defaults.removeObject(forKey: pendingActionKey)
        defaults.removeObject(forKey: pendingProfileIDKey)
        defaults.removeObject(forKey: pendingIssuedAtKey)
        return true
    }

    /// Resolves a human-entered profile name without allowing an empty query
    /// to match the first profile accidentally. Exact matches always win over
    /// substring matches so similarly named profiles remain predictable.
    static func profile(
        named query: String,
        in profiles: [FanControlProfile]
    ) -> FanControlProfile? {
        let normalizedQuery = normalize(query)
        guard !normalizedQuery.isEmpty else { return nil }

        if let exact = profiles.first(where: { normalize($0.name) == normalizedQuery }) {
            return exact
        }
        return profiles.first { normalize($0.name).localizedStandardContains(normalizedQuery) }
    }

    private static func normalize(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}

struct VentiladorMainIntentsPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [VentiladorAutomationIntentsPackage.self] }
}

struct ThermalStatusSnapshot: Codable, Equatable, Sendable {
    let timestamp: Date
    let compositeTemperature: Double
    let maximumTemperature: Double
    let actualFanRPMs: [Double]
    let mode: FanMode?
    let profileName: String
}

enum ThermalStatusPolicy {
    static let maximumSnapshotAge: TimeInterval = 60
    static let minimumPublicationInterval: TimeInterval = 15

    static func shouldPublish(
        previous: ThermalStatusSnapshot?,
        next: ThermalStatusSnapshot,
        now: Date
    ) -> Bool {
        guard let previous else { return true }
        if previous.mode != next.mode || previous.profileName != next.profileName {
            return true
        }
        if abs(previous.maximumTemperature - next.maximumTemperature) >= 1 ||
            abs(previous.compositeTemperature - next.compositeTemperature) >= 1 {
            return true
        }
        if abs(averageRPM(previous.actualFanRPMs) - averageRPM(next.actualFanRPMs)) >= 100 {
            return true
        }
        return now.timeIntervalSince(previous.timestamp) >= minimumPublicationInterval
    }

    static func summary(snapshot: ThermalStatusSnapshot?, now: Date = Date()) -> String {
        guard let snapshot else {
            return "No hay telemetría térmica disponible todavía. Abre Ventilador y vuelve a intentarlo."
        }

        let age = now.timeIntervalSince(snapshot.timestamp)
        guard age.isFinite, age >= -5, age <= maximumSnapshotAge else {
            return "No hay datos térmicos recientes. Ventilador no puede confirmar que el sistema esté estable."
        }

        let validTemperatures = [
            snapshot.compositeTemperature,
            snapshot.maximumTemperature
        ].filter {
            $0.isFinite && ThermalSignalPolicy.validTemperatureRange.contains($0)
        }
        guard let controlTemperature = validTemperatures.max() else {
            return "La lectura de temperatura no es válida. Ventilador no puede confirmar el estado térmico."
        }

        let condition: String
        switch controlTemperature {
        case 95...: condition = "crítico"
        case 85...: condition = "muy caliente"
        case 75...: condition = "elevado"
        default: condition = "estable"
        }

        let validRPMs = snapshot.actualFanRPMs.filter { $0.isFinite && $0 >= 0 }
        let rpmDescription = validRPMs.isEmpty
            ? "sin ventiladores detectados"
            : "promedio \(Int(averageRPM(validRPMs).rounded())) RPM"
        let modeDescription: String
        switch snapshot.mode {
        case .auto: modeDescription = "Automático"
        case .smart: modeDescription = "Inteligente"
        case .gamer: modeDescription = "Gamer"
        case .manual: modeDescription = "Manual"
        case nil: modeDescription = "mixto o no disponible"
        }

        return "Máxima \(String(format: "%.1f", controlTemperature)) °C; estado \(condition); \(rpmDescription). Modo \(modeDescription), perfil \(snapshot.profileName)."
    }

    private static func averageRPM(_ values: [Double]) -> Double {
        let valid = values.filter { $0.isFinite && $0 >= 0 }
        guard !valid.isEmpty else { return 0 }
        return valid.reduce(0, +) / Double(valid.count)
    }
}

struct SetFanAutomationIntent: AppIntent {
    static let title: LocalizedStringResource = "Cambiar modo de Ventilador"
    static let description = IntentDescription(
        "Cambia de forma segura el modo o perfil de ventilación. Requiere que el control ya esté autorizado."
    )
    static var supportedModes: IntentModes { .background }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "Modo")
    var action: FanAutomationAction

    static var parameterSummary: some ParameterSummary {
        Summary("Solicitar modo \(\.$action)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        FanAutomationBridge.enqueue(action: action)
        return .result(dialog: "Modo \(action.localizedName) solicitado. Ventilador comprobará la autorización y sus límites.")
    }
}

struct ActivateProfileIntent: AppIntent {
    static let title: LocalizedStringResource = "Activar perfil de ventilador"
    static let description = IntentDescription("Cambia el perfil activo de control térmico en Ventilador macOS.")
    static var supportedModes: IntentModes { .background }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "Nombre del perfil", description: "Ejemplo: Inteligente, Perfil 3000 RPM")
    var profileName: String

    static var parameterSummary: some ParameterSummary {
        Summary("Activar perfil \(\.$profileName)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = CoolingProfileStore.shared
        let availableProfiles = store.adaptiveProfiles + store.fixedSpeedProfiles
        if let matching = FanAutomationBridge.profile(named: profileName, in: availableProfiles) {
            FanAutomationBridge.enqueue(profileID: matching.id)
            return .result(value: "Perfil '\(matching.name)' solicitado. Ventilador comprobará la autorización y sus límites.")
        }
        return .result(value: "No se encontró ningún perfil con el nombre '\(profileName)'.")
    }
}

struct GetThermalStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Obtener estado térmico"
    static let description = IntentDescription("Devuelve la temperatura del sistema y las RPM actuales de los ventiladores.")
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    static var parameterSummary: some ParameterSummary {
        Summary("Obtener estado térmico y velocidad de ventiladores")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let snapshot = UserDefaults.standard
            .data(forKey: FanAutomationBridge.thermalStatusSnapshotKey)
            .flatMap { try? JSONDecoder().decode(ThermalStatusSnapshot.self, from: $0) }
        return .result(value: ThermalStatusPolicy.summary(snapshot: snapshot))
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
        AppShortcut(
            intent: ActivateProfileIntent(),
            phrases: [
                "Activar un perfil en \(.applicationName)"
            ],
            shortTitle: "Activar Perfil",
            systemImageName: "fan.fill"
        )
        AppShortcut(
            intent: GetThermalStatusIntent(),
            phrases: [
                "Consulta la temperatura en \(.applicationName)",
                "Estado térmico de \(.applicationName)"
            ],
            shortTitle: "Estado térmico",
            systemImageName: "thermometer.medium"
        )
        AppShortcut(
            intent: ActivateCoolingProfileEntityIntent(),
            phrases: ["Selecciona \(\.$profile) en \(.applicationName)"],
            shortTitle: "Elegir perfil",
            systemImageName: "fan.fill"
        )
        AppShortcut(
            intent: GetStructuredThermalStatusIntent(),
            phrases: ["Lectura térmica detallada de \(.applicationName)"],
            shortTitle: "Lectura detallada",
            systemImageName: "thermometer.medium"
        )
        AppShortcut(
            intent: ExportThermalReportIntent(),
            phrases: ["Informe térmico de \(.applicationName)"],
            shortTitle: "Informe térmico",
            systemImageName: "doc.text"
        )
    }
}
