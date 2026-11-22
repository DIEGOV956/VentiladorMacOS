import SwiftUI
import VentiladorAutomationCore

struct AutomationReviewView: View {
    let request: AutomationCommand
    @ObservedObject var monitor: FanMonitorService
    let dismiss: () -> Void
    @State private var errorMessage: String?

    private var profile: FanControlProfile? {
        guard let id = request.profileID else { return nil }
        return (monitor.profileStore.adaptiveProfiles + monitor.profileStore.fixedSpeedProfiles).first { $0.id == id }
    }

    private var title: String {
        if request.profileID != nil { return profile?.name ?? "Perfil no disponible".localized }
        switch request.action {
        case .automatic: return "Automático".localized
        case .intelligent: return "Inteligente".localized
        case .maximum: return "Máximo".localized
        case nil: return "Acción no disponible".localized
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Revisar cambio de ventilación".localized, systemImage: "fan")
                .font(.title2.weight(.semibold))
            Text("Un control externo ha abierto esta solicitud. Revisa el destino antes de aplicarlo.".localized)
                .foregroundStyle(AppPalette.secondaryText)
            LabeledContent("Modo o perfil".localized, value: title)
                .font(.headline)
            if !monitor.canControlFans || !monitor.hasAcceptedCurrentAgreement {
                Label(
                    "Autoriza el control desde la app antes de aplicar un cambio.".localized,
                    systemImage: "lock"
                )
                .foregroundStyle(AppPalette.secondaryText)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AppPalette.warningText)
            }
            HStack {
                Spacer()
                Button("Cancelar".localized, action: dismiss)
                    .keyboardShortcut(.cancelAction)
                Button("Aplicar cambio".localized, action: apply)
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        !monitor.canControlFans || !monitor.hasAcceptedCurrentAgreement
                            || (request.profileID != nil && profile == nil))
            }
        }
        .padding(24)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 260)
        .background(AppPalette.canvas)
    }

    private func apply() {
        guard AutomationCommand.parse(request.url) != nil else {
            errorMessage = "La solicitud caducó. Vuelve a abrir el control.".localized
            return
        }
        guard monitor.canControlFans, monitor.hasAcceptedCurrentAgreement else { return }
        if let profileID = request.profileID {
            guard profile != nil else { return }
            FanAutomationBridge.enqueue(profileID: profileID)
        } else if let action = request.action {
            switch action {
            case .automatic: FanAutomationBridge.enqueue(action: .automatic)
            case .intelligent: FanAutomationBridge.enqueue(action: .intelligent)
            case .maximum: FanAutomationBridge.enqueue(action: .maximum)
            }
        } else {
            return
        }
        monitor.applyPendingShortcutAction()
        dismiss()
    }
}
