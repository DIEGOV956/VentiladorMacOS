import AppIntents
import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// The profile has no matching system schema. It is an app-defined entity for
/// Shortcuts and local Spotlight indexing, without promising Siri discovery.
struct CoolingProfileEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Perfil de ventilación")
    static let defaultQuery = CoolingProfileQuery()
    let id: UUID
    @Property(title: "Nombre") var name: String

    init(profile: FanControlProfile) {
        id = profile.id
        name = profile.name
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "Perfil térmico de Ventilador")
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = CSSearchableItemAttributeSet(contentType: .item)
        attributes.title = name
        attributes.contentDescription = "Perfil de ventilación disponible en Ventilador macOS."
        attributes.keywords = ["Ventilador", "ventilación", "perfil térmico"]
        return attributes
    }
}

struct CoolingProfileQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [CoolingProfileEntity] {
        let requested = Set(identifiers)
        return available.filter { requested.contains($0.id) }.map(CoolingProfileEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [CoolingProfileEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return available.filter { $0.name.localizedStandardContains(query) }.map(CoolingProfileEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [CoolingProfileEntity] {
        available.map(CoolingProfileEntity.init)
    }

    @MainActor
    private var available: [FanControlProfile] {
        let store = CoolingProfileStore.shared
        return store.adaptiveProfiles + store.fixedSpeedProfiles
    }
}

struct ActivateCoolingProfileEntityIntent: AppIntent {
    static let title: LocalizedStringResource = "Activar perfil seleccionado"
    static let description = IntentDescription("Solicita el perfil elegido mediante el control autorizado de la app.")
    static var supportedModes: IntentModes { .background }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "Perfil") var profile: CoolingProfileEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Solicitar perfil \(\.$profile)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let available = try await CoolingProfileQuery().entities(for: [profile.id])
        guard let current = available.first else { throw AutomationIntentError.profileUnavailable }
        FanAutomationBridge.enqueue(profileID: current.id)
        return .result(
            dialog: "Perfil \(current.name) solicitado. Ventilador comprobará la autorización y sus límites.")
    }
}

struct OpenCoolingProfileIntent: OpenIntent {
    static let title: LocalizedStringResource = "Abrir perfil de ventilación"
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Parameter(title: "Perfil") var target: CoolingProfileEntity

    func perform() async throws -> some IntentResult & OpensIntent {
        var url = URLComponents()
        url.scheme = "ventilador"
        url.host = "profile"
        url.queryItems = [URLQueryItem(name: "profileID", value: target.id.uuidString)]
        guard let destination = url.url else { throw AutomationIntentError.profileUnavailable }
        return .result(opensIntent: OpenURLIntent(destination))
    }
}

struct ThermalStateEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Lectura térmica")
    static let defaultQuery = ThermalStateQuery()
    let id: String
    @Property(title: "Fecha de lectura") var timestamp: Date
    @Property(title: "Máxima en grados Celsius") var maximumCelsius: Double
    @Property(title: "Compuesta en grados Celsius") var compositeCelsius: Double
    @Property(title: "RPM medias") var averageRPM: Double
    @Property(title: "Perfil") var profileName: String

    init(snapshot: ThermalStatusSnapshot) {
        id = "latest"
        timestamp = snapshot.timestamp
        maximumCelsius = snapshot.maximumTemperature
        compositeCelsius = snapshot.compositeTemperature
        let valid = snapshot.actualFanRPMs.filter { $0.isFinite && $0 >= 0 }
        averageRPM = valid.isEmpty ? 0 : valid.reduce(0, +) / Double(valid.count)
        profileName = snapshot.profileName
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "Máxima \(maximumCelsius) °C", subtitle: "\(profileName)")
    }
}

struct ThermalStateQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [ThermalStateEntity] {
        guard identifiers.contains("latest") else { return [] }
        return [try Self.current()]
    }

    @MainActor
    static func current(now: Date = Date(), defaults: UserDefaults = .standard) throws -> ThermalStateEntity {
        guard let data = defaults.data(forKey: FanAutomationBridge.thermalStatusSnapshotKey),
            let snapshot = try? JSONDecoder().decode(ThermalStatusSnapshot.self, from: data),
            (0...60).contains(now.timeIntervalSince(snapshot.timestamp)),
            [snapshot.maximumTemperature, snapshot.compositeTemperature].allSatisfy({
                $0.isFinite && ThermalSignalPolicy.validTemperatureRange.contains($0)
            })
        else { throw AutomationIntentError.noRecentTelemetry }
        return ThermalStateEntity(snapshot: snapshot)
    }
}

struct GetStructuredThermalStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Obtener lectura térmica estructurada"
    static let description = IntentDescription(
        "Devuelve fecha, temperaturas, RPM medias y perfil de una lectura de hasta 60 segundos.")
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ThermalStateEntity> {
        .result(value: try ThermalStateQuery.current())
    }
}

struct ExportThermalReportIntent: AppIntent {
    static let title: LocalizedStringResource = "Crear informe térmico de la lectura actual"
    static let description = IntentDescription(
        "Devuelve un informe JSON fechado con la lectura reciente, sin historial ni procesos.")
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        _ = try ThermalStateQuery.current()
        guard let data = UserDefaults.standard.data(forKey: FanAutomationBridge.thermalStatusSnapshotKey) else {
            throw AutomationIntentError.noRecentTelemetry
        }
        return .result(value: IntentFile(data: data, filename: "Ventilador-lectura-termica.json", type: .json))
    }
}

enum AutomationIntentError: LocalizedError {
    case noRecentTelemetry, profileUnavailable
    var errorDescription: String? {
        switch self {
        case .noRecentTelemetry: "No hay una lectura térmica válida de los últimos 60 segundos. Abre Ventilador."
        case .profileUnavailable: "Este perfil ya no está disponible. Selecciona uno de los perfiles actuales."
        }
    }
}
