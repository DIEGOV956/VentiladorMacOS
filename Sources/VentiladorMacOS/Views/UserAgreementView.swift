// UserAgreementView.swift

import SwiftUI

struct UserAgreementView: View {
    @Environment(\.dismiss) private var dismiss

    let isAlreadyAccepted: Bool
    let onAccept: () -> Void

    @ObservedObject private var langManager = LanguageManager.shared
    @State private var confirmsUnderstanding = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    disclosureStrip

                    ForEach(UserAgreement.sections) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(section.id). \(section.title.localized)")
                                .font(.headline)
                            Text(section.body.localized)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }

                    Text("Este texto es una base contractual técnica y transparente; antes de distribuir comercialmente la aplicación conviene que un abogado de la jurisdicción correspondiente lo revise.".localized)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 4)
                }
                .padding(22)
            }
            .scrollEdgeEffectStyle(.hard, for: .bottom)

            Divider()
            footer
        }
        .frame(width: 680, height: 720)
    }

    private var header: some View {
        HStack(spacing: 13) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 28))
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 2) {
                Text("Acuerdo de usuario y privacidad".localized)
                    .font(.title3.weight(.bold))
                Text("Versión %@ · vigente desde %@".localized(UserAgreement.version, UserAgreement.effectiveDate.localized))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if isAlreadyAccepted {
                Label("Aceptado".localized, systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            }
        }
        .padding(18)
    }

    private var disclosureStrip: some View {
        HStack(spacing: 10) {
            disclosure("Sin telemetría".localized, icon: "network.slash", color: .green)
            disclosure("Aprendizaje local".localized, icon: "brain.head.profile", color: .purple)
            disclosure("Control opcional".localized, icon: "lock.shield", color: .orange)
            disclosure("Datos eliminables".localized, icon: "trash", color: .blue)
        }
    }

    private func disclosure(_ title: String, icon: String, color: Color) -> some View {
        Label(title, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .glassEffect(.regular.tint(color.opacity(0.10)), in: Capsule())
    }

    private var footer: some View {
        VStack(spacing: 12) {
            if !isAlreadyAccepted {
                Toggle(
                    "He leído y comprendo el control SMC, el componente privilegiado y el tratamiento local de datos.".localized,
                    isOn: $confirmsUnderstanding
                )
                .toggleStyle(.checkbox)
            }

            HStack {
                Button((isAlreadyAccepted ? "Cerrar" : "Continuar solo con monitoreo").localized) {
                    dismiss()
                }

                Spacer()

                if !isAlreadyAccepted {
                    Button("Aceptar y habilitar control".localized) {
                        onAccept()
                        dismiss()
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.green)
                    .disabled(!confirmsUnderstanding)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(18)
    }
}
