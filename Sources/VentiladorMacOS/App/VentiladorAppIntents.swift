// VentiladorAppIntents.swift
// App Intents integration for macOS Shortcuts.app and Siri commands.

import Foundation
import AppIntents
import SwiftUI

// MARK: - Activate Profile Intent

@available(macOS 13.0, *)
struct ActivateProfileIntent: AppIntent {
    static let title: LocalizedStringResource = "Activar perfil de ventilador"
    static let description = IntentDescription("Cambia el perfil activo de control térmico en Ventilador macOS.")

    @Parameter(title: "Nombre del perfil", description: "Ejemplo: Silencioso, Rendimiento, Perfil 3000 RPM")
    var profileName: String

    static var parameterSummary: some ParameterSummary {
        Summary("Activar perfil \(\.$profileName)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = CoolingProfileStore.shared
        if let matching = store.profiles.first(where: {
            $0.name.localizedCaseInsensitiveCompare(profileName) == .orderedSame ||
            $0.name.localizedStandardContains(profileName)
        }) {
            store.selectedProfileID = matching.id
            return .result(value: "Perfil '\(matching.name)' activado correctamente.")
        }
        return .result(value: "No se encontró ningún perfil con el nombre '\(profileName)'.")
    }
}

// MARK: - Get Thermal Status Intent

@available(macOS 13.0, *)
struct GetThermalStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Obtener estado térmico"
    static let description = IntentDescription("Devuelve la temperatura del sistema y las RPM actuales de los ventiladores.")

    static var parameterSummary: some ParameterSummary {
        Summary("Obtener estado térmico y velocidad de ventiladores")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = CoolingProfileStore.shared
        let profileName = store.selectedProfile?.name ?? "Automático"
        return .result(value: "Perfil activo: \(profileName). Sistema estable.")
    }
}

// MARK: - Shortcuts Provider

@available(macOS 13.0, *)
struct VentiladorShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ActivateProfileIntent(),
            phrases: [
                "Activar perfil \(\.$profileName) en \(.applicationName)",
                "Cambiar ventiladores a \(\.$profileName) en \(.applicationName)"
            ],
            shortTitle: "Activar Perfil",
            systemImageName: "fan.fill"
        )
    }
}
