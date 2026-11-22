// UserAgreementView.swift

import SwiftUI

struct UserAgreementView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme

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
                                .foregroundStyle(AppPalette.secondaryText)
                                .textSelection(.enabled)
                        }
                    }

                    Text("Este texto es una base contractual técnica y transparente; antes de distribuir comercialmente la aplicación conviene que un abogado de la jurisdicción correspondiente lo revise.".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                        .padding(.top, 4)
                }
                .padding(22)
            }
            .scrollEdgeEffectStyle(.hard, for: .bottom)

            Divider()
            footer
        }
        .frame(width: 680, height: 720)
        .background(AppPalette.surface)
        .tint(theme.accent)
    }

    private var header: some View {
        HStack(spacing: 13) {
            Image(systemName: "checkmark.shield.fill")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 28))
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Acuerdo de usuario y privacidad".localized)
                    .font(.title3.weight(.bold))
                Text("Versión %@ · vigente desde %@".localized(UserAgreement.version, UserAgreement.effectiveDate.localized))
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
            }

            Spacer()

            if isAlreadyAccepted {
                Label("Aceptado".localized, systemImage: "checkmark.circle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppPalette.successText)
            }
        }
        .padding(18)
    }

    private var disclosureStrip: some View {
        HStack(spacing: 10) {
            disclosure("Sin telemetría".localized, icon: "network.slash")
            disclosure("Aprendizaje local".localized, icon: "brain.head.profile")
            disclosure("Control opcional".localized, icon: "lock.shield")
            disclosure("Datos eliminables".localized, icon: "trash")
        }
    }

    private func disclosure(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .symbolRenderingMode(.hierarchical)
            .font(.caption.weight(.semibold))
            .foregroundStyle(theme.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(theme.subtleFill, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(AppPalette.separator, lineWidth: 0.5)
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel(title)
            .help(title)
    }

    private var footer: some View {
        VStack(spacing: 12) {
            if !isAlreadyAccepted {
                Toggle(
                    "He leído y comprendo el control SMC, el componente privilegiado y el tratamiento local de datos.".localized,
                    isOn: $confirmsUnderstanding
                )
                .toggleStyle(.checkbox)
                .accessibilityLabel("Confirmar lectura y entendimiento del acuerdo".localized)
                .accessibilityHint("Marca esta casilla para habilitar el botón de aceptación".localized)
            }

            HStack {
                Button((isAlreadyAccepted ? "Cerrar" : "Continuar solo con monitoreo").localized) {
                    dismiss()
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
                .help("Cierra esta ventana (Esc)".localized)

                Spacer()

                if !isAlreadyAccepted {
                    Button("Aceptar y habilitar control".localized) {
                        onAccept()
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accentFill)
                    .foregroundStyle(.white)
                    .disabled(!confirmsUnderstanding)
                    .keyboardShortcut(.defaultAction)
                    .help("Acepta el acuerdo y habilita el control manual de ventiladores (Intro)".localized)
                }
            }
        }
        .padding(18)
    }
}
