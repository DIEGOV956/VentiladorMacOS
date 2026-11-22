import SwiftUI

/// Scene focus keeps dashboard shortcuts out of profile editors and Settings.
struct DashboardActions {
    var showSensors: () -> Void
    var showHistory: () -> Void
    var showPhysicalMap: () -> Void
    var searchSensors: () -> Void
    var showLearning: () -> Void
    var createProfile: () -> Void
}

private struct DashboardActionsKey: FocusedValueKey {
    typealias Value = DashboardActions
}

extension FocusedValues {
    var dashboardActions: DashboardActions? {
        get { self[DashboardActionsKey.self] }
        set { self[DashboardActionsKey.self] = newValue }
    }
}

struct DashboardCommands: Commands {
    @FocusedValue(\.dashboardActions) private var actions

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Crear perfil…".localized) { actions?.createProfile() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(actions == nil)
        }
        CommandGroup(after: .toolbar) {
            Button("Sensores".localized) { actions?.showSensors() }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(actions == nil)
            Button("Historial".localized) { actions?.showHistory() }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(actions == nil)
            Button("Mapa físico".localized) { actions?.showPhysicalMap() }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(actions == nil)
            Divider()
            Button("Buscar sensores…".localized) { actions?.searchSensors() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(actions == nil)
            Button("Motor inteligente local".localized) { actions?.showLearning() }
                .keyboardShortcut("5", modifiers: .command)
                .disabled(actions == nil)
        }
    }
}
