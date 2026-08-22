// MenuBarView.swift
// Compact native macOS menu-bar panel.

import SwiftUI
import AppKit

private enum MenuBarModeChoice: Hashable {
    case automatic
    case smart
    case manual
    case mixed

    init(mode: FanMode?) {
        switch mode {
        case .auto: self = .automatic
        case .smart, .gamer: self = .smart
        case .manual: self = .manual
        case nil: self = .mixed
        }
    }

    var fanMode: FanMode? {
        switch self {
        case .automatic: .auto
        case .smart: .smart
        case .manual: .manual
        case .mixed: nil
        }
    }
}

struct MenuBarView: View {
    @ObservedObject var monitor: FanMonitorService
    @Environment(\.openWindow) private var openWindow
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var showUserAgreement = false
    @State private var showCreateProfileSheet = false
    @ObservedObject private var langManager = LanguageManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if !monitor.fans.isEmpty {
                Divider()
                fanStatus

                if monitor.canControlFans {
                    controlSection
                } else {
                    authorization
                }
            }

            if !monitor.sensors.isEmpty {
                Divider()
                sensorSummary
            }

            if let error = monitor.controlErrorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Divider()
            footer
        }
        .padding(14)
        .frame(width: 344)
        .onAppear { synchronizeMenuBarActivity() }
        .onChange(of: controlActiveState) { _, _ in
            synchronizeMenuBarActivity()
        }
        .onDisappear { monitor.isMenuBarVisible = false }
        .sheet(isPresented: $showUserAgreement) {
            UserAgreementView(
                isAlreadyAccepted: monitor.hasAcceptedCurrentAgreement,
                onAccept: { monitor.acceptCurrentAgreement() }
            )
        }
        .sheet(isPresented: $showCreateProfileSheet) {
            QuickCreateProfileSheet(monitor: monitor)
        }
    }

    private func synchronizeMenuBarActivity() {
        monitor.isMenuBarVisible = controlActiveState == .key
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "fan.fill")
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(modeColor)

            VStack(alignment: .leading, spacing: 1) {
                Text("Ventilador".localized)
                    .font(.headline)
                HStack(spacing: 4) {
                    Circle()
                        .fill(monitor.isConnected ? Color.green : Color.red)
                        .frame(width: 6, height: 6)
                    Text(monitor.isConnected ? "SMC conectado".localized : "Sin conexión SMC".localized)
                    Text("·")
                    Text(modeTitle(for: unifiedMode))
                        .fontWeight(.medium)
                        .foregroundStyle(modeColor)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(monitor.menuBarTemperature, format: .number.precision(.fractionLength(0)))
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: monitor.menuBarTemperature))
                Text("°")
                    .font(.headline)
            }
        }
    }

    private var fanStatus: some View {
        sectionCard {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("Ventiladores".localized)
                ForEach(monitor.fans) { fan in
                    HStack(spacing: 8) {
                        Image(systemName: fan.isStopped ? "pause.circle.fill" : "fan.fill")
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(fanColor(fan.speedPercentage))
                        Text(fan.id == 0 ? "Izquierdo".localized : fan.id == 1 ? "Derecho".localized : fan.name)
                        Spacer()

                        VStack(alignment: .trailing, spacing: 1) {
                            if fan.isStopped && fan.mode == .auto {
                                Text("Detenido por macOS".localized)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.secondary)
                            } else {
                                HStack(alignment: .firstTextBaseline, spacing: 3) {
                                    Text(fan.actualRPM, format: .number.precision(.fractionLength(0)))
                                        .fontWeight(.semibold)
                                        .monospacedDigit()
                                        .contentTransition(.numericText(value: fan.actualRPM))
                                    Text("RPM")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            if unifiedMode == nil {
                                Text(modeTitle(for: fan.mode))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    private var controlSection: some View {
        sectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    sectionTitle("Modo".localized)
                    Spacer()
                    if !monitor.pendingFanControls.isEmpty {
                        ProgressView()
                            .controlSize(.small)
                        Text("Aplicando".localized)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Picker("Modo".localized, selection: modeChoiceBinding) {
                    Text("Auto".localized).tag(MenuBarModeChoice.automatic)
                    Text("Inteligente".localized).tag(MenuBarModeChoice.smart)
                    Text("Manual".localized).tag(MenuBarModeChoice.manual)
                    if currentModeChoice == .mixed {
                        Text("Mixto".localized).tag(MenuBarModeChoice.mixed)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(!monitor.pendingFanControls.isEmpty)
                .accessibilityHint("Selecciona el modo para todos los ventiladores.".localized)

                if currentModeChoice == .smart {
                    smartProfileControl
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else if currentModeChoice == .manual {
                    manualControls
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(.snappy(duration: 0.22), value: currentModeChoice)
    }

    private var authorization: some View {
        HStack(spacing: 10) {
            Image(systemName: monitor.hasAcceptedCurrentAgreement ? "lock.shield.fill" : "doc.text.fill")
                .foregroundStyle(.orange)
            Text((monitor.hasAcceptedCurrentAgreement ? "Control en modo de solo lectura" : "Acuerdo pendiente").localized)
                .font(.caption)
            Spacer()
            Button((monitor.hasAcceptedCurrentAgreement ? "Autorizar" : "Revisar").localized) {
                if monitor.hasAcceptedCurrentAgreement {
                    monitor.installPrivilegedHelper()
                } else {
                    showUserAgreement = true
                }
            }
            .buttonStyle(.glassProminent)
            .controlSize(.small)
            .disabled(monitor.isInstallingHelper)
        }
        .padding(10)
        .glassEffect(
            .regular.tint(.orange.opacity(0.12)),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private var sensorSummary: some View {
        sectionCard {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Temperaturas".localized)
                ForEach(temperatureMetrics) { metric in
                    HStack {
                        Label(metric.category.displayName, systemImage: metric.category.systemImage)
                            .lineLimit(1)
                        Spacer()
                        Text(metric.temperature, format: .number.precision(.fractionLength(1)))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(temperatureColor(metric.temperature))
                        Text("°C")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                openWindow(id: "main")
                NSApplication.shared.activate()
            } label: {
                Label("Abrir panel".localized, systemImage: "macwindow")
            }
            .buttonStyle(.glassProminent)

            SettingsLink {
                Label("Ajustes".localized, systemImage: "gearshape")
            }

            Spacer()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .help("Salir".localized)
            .tint(.secondary)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func sectionCard<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(11)
            .background(
                .regularMaterial,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
    }

    private func manualPresetButton(
        _ title: String,
        icon: String,
        tint: Color = .accentColor,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: isSelected ? "checkmark.circle.fill" : icon)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .tint(tint)
    }

    private func applySpeed(_ percentage: Double) {
        for fan in monitor.fans {
            let rpm = fan.minimumRPM + (fan.maximumRPM - fan.minimumRPM) * percentage
            monitor.setFanTargetRPM(fan.id, rpm: rpm)
        }
    }

    private func fanColor(_ percentage: Double) -> Color {
        switch percentage {
        case ..<0.5: .blue
        case ..<0.8: .orange
        default: .red
        }
    }

    private var smartProfileControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 8) {
                Picker("Perfil activo".localized, selection: selectedProfileBinding) {
                    ForEach(monitor.profileStore.adaptiveProfiles) { profile in
                        Text(profile.name.localized)
                        .tag(Optional(profile.id))
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity)

                Button {
                    showCreateProfileSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.glass)
                .help("Nuevo".localized)
            }
        }
    }

    private var manualControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            sectionTitle("Velocidad".localized)
            HStack(spacing: 8) {
                manualPresetButton(
                    "50 %",
                    icon: "gauge.with.dots.needle.50percent",
                    isSelected: manualFraction.map { abs($0 - 0.5) <= 0.05 } ?? false
                ) {
                    applySpeed(0.5)
                }
                manualPresetButton(
                    "Máximo".localized,
                    icon: "wind",
                    tint: .red,
                    isSelected: manualFraction.map { $0 >= 0.95 } ?? false
                ) {
                    applySpeed(1)
                }
            }

            if !monitor.profileStore.fixedSpeedProfiles.isEmpty {
                Menu {
                    ForEach(monitor.profileStore.fixedSpeedProfiles) { profile in
                        Button {
                            monitor.activateProfile(profile)
                        } label: {
                            HStack {
                                Text(profile.name.localized)
                                if let fixedRPM = profile.fixedSpeedRPM {
                                    Text("(\(fixedRPM) RPM)")
                                }
                                if activeFixedSpeedProfile?.id == profile.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack {
                        Label(
                            activeFixedSpeedProfile?.name.localized ?? "Perfiles".localized,
                            systemImage: "slider.horizontal.3"
                        )
                        Spacer()
                        if let fixedRPM = activeFixedSpeedProfile?.fixedSpeedRPM {
                            Text("\(fixedRPM) RPM")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .menuStyle(.button)
                .buttonStyle(.glass)
            }
        }
    }

    private var unifiedMode: FanMode? {
        MenuBarPresentationPolicy.unifiedMode(in: monitor.fans)
    }

    private var currentModeChoice: MenuBarModeChoice {
        MenuBarModeChoice(mode: unifiedMode)
    }

    private var modeChoiceBinding: Binding<MenuBarModeChoice> {
        Binding(
            get: { currentModeChoice },
            set: { choice in
                guard let mode = choice.fanMode else { return }
                if mode == .smart {
                    monitor.activateSmartMode()
                    return
                }
                for fan in monitor.fans {
                    monitor.setFanMode(fan.id, mode: mode)
                }
            }
        )
    }

    private var selectedProfileBinding: Binding<UUID?> {
        Binding(
            get: {
                let selected = monitor.profileStore.selectedProfile
                return selected?.fixedSpeedRPM == nil
                    ? selected?.id
                    : monitor.profileStore.adaptiveProfiles.first?.id
            },
            set: { profileID in
                guard let profileID,
                      let profile = monitor.profileStore.adaptiveProfiles.first(where: {
                          $0.id == profileID
                      }) else {
                    return
                }
                monitor.activateProfile(profile)
            }
        )
    }

    private var manualFraction: Double? {
        MenuBarPresentationPolicy.manualTargetFraction(in: monitor.fans)
    }

    private var activeFixedSpeedProfile: FanControlProfile? {
        guard currentModeChoice == .manual else { return nil }
        return monitor.profileStore.fixedSpeedProfiles.first { profile in
            guard let fixedRPM = profile.fixedSpeedRPM else { return false }
            return monitor.fans.allSatisfy { fan in
                guard fan.mode == .manual else { return false }
                let target = fan.targetRPM ?? fan.actualRPM
                return target.isFinite && abs(target - Double(fixedRPM)) <= 25
            }
        }
    }

    private var temperatureMetrics: [MenuBarTemperatureMetric] {
        MenuBarPresentationPolicy.temperatureMetrics(from: monitor.sensors)
    }

    private var modeColor: Color {
        switch unifiedMode {
        case .auto: return .blue
        case .smart, .gamer:
            return monitor.profileStore.selectedProfile?.name == "Gamer" ? .purple : .cyan
        case .manual: return .orange
        case nil: return .secondary
        }
    }

    private func modeTitle(for mode: FanMode?) -> String {
        switch mode {
        case .auto: return "Auto".localized
        case .smart, .gamer:
            if monitor.profileStore.selectedProfile?.name == "Gamer" {
                return "Inteligente (Gamer)".localized
            }
            return "Inteligente".localized
        case .manual: return "Manual".localized
        case nil: return "Mixto".localized
        }
    }

    private func temperatureColor(_ temperature: Double) -> Color {
        switch temperature {
        case ..<50: .green
        case 50..<70: .yellow
        case 70..<85: .orange
        default: .red
        }
    }
}
