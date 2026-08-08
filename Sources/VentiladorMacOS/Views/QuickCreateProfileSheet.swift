// QuickCreateProfileSheet.swift
// Dedicated modal sheet to quickly create and save custom fixed-speed or curve fan profiles.

import SwiftUI

struct QuickCreateProfileSheet: View {
    @ObservedObject var monitor: FanMonitorService
    @Environment(\.dismiss) private var dismiss

    @State private var profileName: String = ""
    @State private var isFixedSpeed: Bool = true
    @State private var targetRPM: Double = 3000

    private var minRPM: Double {
        monitor.fans.first?.minimumRPM ?? 1200
    }

    private var maxRPM: Double {
        monitor.fans.first?.maximumRPM ?? 6800
    }

    var body: some View {
        VStack(spacing: 18) {
            // Header
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(.cyan.opacity(0.18))
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.cyan)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Crear Perfil Personalizado".localized)
                        .font(.headline.weight(.bold))
                    Text("Guarda la velocidad y nombre de perfil que tú quieras".localized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                // Name Field
                VStack(alignment: .leading, spacing: 6) {
                    Text("Nombre del perfil".localized)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    TextField("Ej: Silencioso 3000 RPM, Render 5000 RPM...".localized, text: $profileName)
                        .textFieldStyle(.roundedBorder)
                        .font(.body)
                }

                // Profile Mode Picker
                VStack(alignment: .leading, spacing: 6) {
                    Text("Tipo de perfil".localized)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Picker("Modo", selection: $isFixedSpeed) {
                        Text("Velocidad Fija (Manual)".localized).tag(true)
                        Text("Curva Térmica Inteligente".localized).tag(false)
                    }
                    .pickerStyle(.segmented)
                }

                if isFixedSpeed {
                    // RPM Speed Slider Card
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Velocidad Constante".localized)
                                .font(.subheadline.weight(.semibold))

                            Spacer()

                            HStack(spacing: 4) {
                                Text("\(Int(targetRPM))")
                                    .font(.title2.weight(.bold))
                                    .monospacedDigit()
                                    .foregroundStyle(.cyan)
                                Text("RPM")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Slider(value: $targetRPM, in: minRPM...maxRPM, step: 100)
                            .tint(.cyan)

                        HStack {
                            Text("Mín: \(Int(minRPM)) RPM")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Spacer()
                            Text("Máx: \(Int(maxRPM)) RPM")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(14)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    Text("El perfil ajustará la velocidad según la temperatura de los componentes.".localized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(12)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }

            Spacer()

            // Actions
            HStack(spacing: 12) {
                Button("Cancelar".localized) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    saveProfile()
                } label: {
                    Label("Guardar Perfil".localized, systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(.glassProminent)
                .tint(.cyan)
                .keyboardShortcut(.defaultAction)
                .disabled(profileName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 480, height: 430)
        .onAppear {
            if targetRPM < minRPM { targetRPM = minRPM }
            if targetRPM > maxRPM { targetRPM = maxRPM }
            if profileName.isEmpty {
                profileName = "Perfil \(Int(targetRPM)) RPM"
            }
        }
    }

    private func saveProfile() {
        let name = profileName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }

        if isFixedSpeed {
            let profile = monitor.profileStore.addFixedSpeedProfile(
                name: name,
                rpm: Int(targetRPM)
            )
            monitor.activateProfile(profile)
        } else {
            monitor.profileStore.addCustomProfile()
            if var current = monitor.profileStore.selectedProfile {
                current.name = name
                monitor.profileStore.update(current)
                monitor.activateProfile(current)
            }
        }

        dismiss()
    }
}
