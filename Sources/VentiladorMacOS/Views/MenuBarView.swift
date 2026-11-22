// MenuBarView.swift
// Compact native macOS menu-bar panel.

import SwiftUI
import AppKit

extension MenuBarPresentationPolicy {
    static func maximumFanRPM(in fans: [Fan]) -> Int? {
        fans.lazy.map(\.actualRPM).filter { $0.isFinite && $0 >= 0 }.max()?.safeInt
    }

    static func matchesManualTarget(in fans: [Fan], range: ClosedRange<Double>) -> Bool {
        !fans.isEmpty && fans.allSatisfy { fan in
            manualTargetFraction(in: [fan]).map(range.contains) ?? false
        }
    }
}

extension FanMenuControlState {
    @MainActor
    func requestAutomatic(using monitor: FanMonitorService) -> Bool {
        guard canRequestAutomaticControl else { return false }
        if isFanTestRunning {
            monitor.cancelFanTest()
            return true
        }
        return monitor.activateQuickPreset(.macOSAuto)
    }
}

enum MenuBarPanelLayoutPolicy {
    static let width: CGFloat = 344
    static let minimumHeight: CGFloat = 320
    static let maximumHeight: CGFloat = 720

    static func height(availableScreenHeight: CGFloat?) -> CGFloat {
        guard let availableScreenHeight, availableScreenHeight.isFinite, availableScreenHeight > 24 else {
            return maximumHeight
        }
        return min(maximumHeight, availableScreenHeight - 24)
    }

    static func fittedHeight(contentHeight: CGFloat, availableScreenHeight: CGFloat?) -> CGFloat {
        let maxAllowed = height(availableScreenHeight: availableScreenHeight)
        return min(max(contentHeight, minimumHeight), maxAllowed)
    }
}

private struct MenuBarContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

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
    @Environment(\.openSettings) private var openSettings
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale
    @Environment(\.appTheme) private var theme
    @AppStorage("showMenuBarFanSpeed") private var showMenuBarFanSpeed = false
    @AppStorage("menuBarDualDisplay") private var menuBarDualDisplay = false
    @AppStorage("menuBarDynamicColor") private var menuBarDynamicColor = true
    @State private var showUserAgreement = false
    @State private var showCreateProfileSheet = false
    @State private var contentHeight: CGFloat = 460
    @ObservedObject private var langManager = LanguageManager.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                header
                if monitor.isUsingSimulatedTelemetry {
                    Text("Vista previa: datos simulados".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }

                if !monitor.fans.isEmpty {
                    fanStatus
                    controlSection

                    if !monitor.canControlFans {
                        if monitor.hasAcceptedCurrentAgreement && monitor.helperAvailable {
                            safetyStatus
                        } else {
                            authorization
                        }
                    }
                } else {
                    fanlessSection
                }

                if !monitor.sensors.isEmpty {
                    sensorSummary
                }

                thermalContributorsSection

                if let error = monitor.controlErrorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(AppPalette.dangerText)
                        .padding(.horizontal, 4)
                }

                footer
            }
            .padding(14)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: MenuBarContentHeightKey.self, value: proxy.size.height)
                }
            )
        }
        .frame(
            width: MenuBarPanelLayoutPolicy.width,
            height: panelHeight
        )
        // MenuBarExtra supplies the system's native glass. An opaque canvas
        // here used to hide that material across the entire panel.
        .background {
            if reduceTransparency { AppPalette.canvas }
        }
        .tint(theme.accent)
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .onPreferenceChange(MenuBarContentHeightKey.self) { measuredHeight in
            if measuredHeight > 0 && abs(measuredHeight - contentHeight) > 2 {
                contentHeight = measuredHeight
            }
        }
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
            QuickCreateProfileSheet(monitor: monitor, initialType: .fixedSpeed)
        }
    }

    private var panelHeight: CGFloat {
        MenuBarPanelLayoutPolicy.fittedHeight(
            contentHeight: contentHeight,
            availableScreenHeight: NSScreen.main?.visibleFrame.height
        )
    }

    private func synchronizeMenuBarActivity() {
        monitor.isMenuBarVisible = controlActiveState == .key
    }

    private var header: some View {
        HStack(spacing: 10) {
            AppBrandIconView(size: 26)

            VStack(alignment: .leading, spacing: 1) {
                Text("Ventilador".localized)
                    .font(.headline)
                HStack(spacing: 4) {
                    Circle()
                        .fill(monitor.hasThermalConnection ? AppPalette.successText : AppPalette.dangerText)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(monitor.thermalConnectionDescription.localized)
                    Text("·")
                    Text(modeTitle(for: unifiedMode))
                        .fontWeight(.medium)
                        .foregroundStyle(modeColor)
                }
                .font(.caption)
                .foregroundStyle(AppPalette.secondaryText)
            }

            Spacer()

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                headerTemperature
                if (showMenuBarFanSpeed || menuBarDualDisplay) && !monitor.fans.isEmpty {
                    Text("·")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.secondary.opacity(0.6))
                        .accessibilityHidden(true)
                    headerFanSpeed
                }
            }
        }
    }

    private var headerTemperature: some View {
        let temperature = monitor.menuBarTemperature
        let valid = temperature.isFinite && temperature > 0
        let reading = valid ? temperature.formatted(.number.precision(.fractionLength(0)).locale(locale)) : "—"
        return HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(reading)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(menuBarDynamicColor ? temperatureColor(temperature) : .primary)
                .contentTransition(.numericText(value: valid ? temperature : 0))
            Text("°C")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppPalette.secondaryText)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Temperaturas".localized)
        .accessibilityValue(valid ? "\(reading) °C" : "No disponible".localized)
    }

    private var headerFanSpeed: some View {
        let rpm = MenuBarPresentationPolicy.maximumFanRPM(in: monitor.fans)
        let reading = rpm?.formatted(.number.locale(locale)) ?? "—"
        return HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(reading)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
            Text("RPM")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppPalette.secondaryText)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Velocidad".localized)
        .accessibilityValue(rpm == nil ? "No disponible".localized : "\(reading) \("revoluciones por minuto".localized)")
    }

    private var fanStatus: some View {
        sectionCard {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Ventiladores".localized)
                ForEach(monitor.fans) { fan in
                    HStack(spacing: 8) {
                        DynamicHalftoneFanView(
                            rpm: fan.actualRPM,
                            maxRPM: fan.maximumRPM,
                            isStopped: fan.isStopped,
                            color: theme.accent,
                            size: 16,
                            allowsLiveAnimation: monitor.isMenuBarVisible
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fanDisplayName(for: fan))
                            if fan.mode == .smart || fan.mode == .gamer {
                                HStack(spacing: 3) {
                                    Image(systemName: fan.thermalSourceBinding.systemImage)
                                        .font(.system(size: 8))
                                    Text("Referencia: %@".localized(fan.thermalSourceBinding.shortTitle))
                                        .font(.system(size: 10, weight: .medium))
                                }
                                .foregroundStyle(AppPalette.secondaryText)
                                .help("Referencia térmica configurada para Inteligente. La protección también considera el punto más caliente; las RPM corresponden al ventilador.".localized)
                            }
                        }
                        Spacer()

                        VStack(alignment: .trailing, spacing: 1) {
                            if fan.isStopped && fan.mode == .auto {
                                Text("Detenido por macOS".localized)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(AppPalette.secondaryText)
                            } else {
                                HStack(alignment: .firstTextBaseline, spacing: 3) {
                                    Text(fan.actualRPM, format: .number.precision(.fractionLength(0)))
                                        .fontWeight(.semibold)
                                        .monospacedDigit()
                                        .contentTransition(.numericText(value: fan.actualRPM))
                                    Text("RPM")
                                        .font(.caption2)
                                        .foregroundStyle(AppPalette.secondaryText)
                                }
                            }

                            if unifiedMode == nil {
                                Text(modeTitle(for: fan.mode))
                                    .font(.caption2)
                                    .foregroundStyle(AppPalette.secondaryText)
                            }
                        }
                    }
                    .font(.subheadline)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(fanAccessibilityLabel(for: fan))
                }
            }
        }
    }

    private var fanlessSection: some View {
        sectionCard {
            HStack(spacing: 8) {
                Image(systemName: "fan.slash")
                    .font(.subheadline)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(AppPalette.secondaryText)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text((monitor.reportedFanCount == 0 ? "Refrigeración pasiva" : "Ventiladores no disponibles").localized)
                        .font(.subheadline.weight(.medium))
                    Text(monitor.fanAvailabilityDescription.localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func fanDisplayName(for fan: Fan) -> String {
        MenuBarPresentationPolicy.fanDisplayName(
            index: fan.id,
            totalFans: monitor.fans.count,
            fallbackName: fan.name
        )
    }

    private func fanAccessibilityLabel(for fan: Fan) -> String {
        let name = fanDisplayName(for: fan)
        let modeSuffix = unifiedMode == nil ? ", \(modeTitle(for: fan.mode))" : ""
        let referenceSuffix = FanControlModePolicy.usesAdaptiveTarget(fan.mode)
            ? ", \("Referencia: %@".localized(fan.thermalSourceBinding.shortTitle))" : ""
        if fan.isStopped && fan.mode == .auto {
            return "\(name): \("Detenido por macOS".localized)\(modeSuffix)"
        }
        return "\(name): \(fan.actualRPM.safeInt) RPM\(modeSuffix)\(referenceSuffix)"
    }

    private var controlSection: some View {
        sectionCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    sectionTitle("Modo".localized)
                    Spacer()
                    if !monitor.canControlFans {
                        Text("Solo lectura".localized)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(AppPalette.secondaryText)
                    } else if !monitor.pendingFanControls.isEmpty {
                        ProgressView()
                            .controlSize(.small)
                        Text("Aplicando".localized)
                            .font(.caption)
                            .foregroundStyle(AppPalette.secondaryText)
                    }
                }

                FanModeSelector(
                    mode: unifiedMode,
                    canActivate: fanMenuControlState.canActivateProfile,
                    canRequestAutomatic: fanMenuControlState.canRequestAutomaticControl,
                    onSelect: selectFanMode
                )
                .accessibilityLabel("Modo global de ventilación".localized)
                .accessibilityHint("Selecciona el modo para todos los ventiladores.".localized)
                .help("Selecciona el modo de control de ventiladores".localized)

                if currentModeChoice == .smart && monitor.canControlFans {
                    smartProfileControl
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else if currentModeChoice == .manual && monitor.canControlFans {
                    manualControls
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else if currentModeChoice == .automatic {
                    Text("macOS controla la velocidad de los ventiladores.".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: currentModeChoice)
    }

    private var authorization: some View {
        HStack(spacing: 10) {
            Image(systemName: monitor.hasAcceptedCurrentAgreement ? "lock.shield.fill" : "doc.text.fill")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(theme.accent)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            Text((monitor.hasAcceptedCurrentAgreement ? "Control en modo de solo lectura" : "Acuerdo pendiente").localized)
                .font(.caption)
            Spacer()
            Button {
                if monitor.hasAcceptedCurrentAgreement {
                    monitor.installPrivilegedHelper()
                } else {
                    showUserAgreement = true
                }
            } label: {
                HStack(spacing: 4) {
                    if monitor.isInstallingHelper {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text((monitor.hasAcceptedCurrentAgreement ? "Autorizar" : "Revisar").localized)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accentFill)
            .controlSize(.small)
            .disabled(monitor.isInstallingHelper)
            .help(monitor.hasAcceptedCurrentAgreement ? "Instalar componente privilegiado para control manual (SMC)".localized : "Revisar acuerdo de usuario".localized)
            .accessibilityHint(monitor.hasAcceptedCurrentAgreement ? "Solicita autorización del sistema para controlar ventiladores".localized : "Abre los términos de servicio y privacidad".localized)
        }
        .padding(12)
        .background(
            AppPalette.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(theme.subtleFill)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(theme.accent.opacity(0.24), lineWidth: 0.5)
        }
    }

    private var safetyStatus: some View {
        HStack(spacing: 10) {
            Image(systemName: monitor.isPowerTransitionSafetyActive
                ? "bolt.horizontal.circle.fill"
                : "thermometer.medium")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(AppPalette.warningText)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(monitor.isSystemThermalSafetyActive || monitor.isSystemThermalHandoffInProgress
                    ? "Control térmico de macOS".localized
                    : monitor.isAutomaticRecoveryPending
                        ? "Recuperación de Automático pendiente".localized
                    : monitor.hasUnavailableFanLimits
                        ? "Límites de RPM no disponibles".localized
                    : monitor.isPowerTransitionSafetyActive
                        ? "Pausa de seguridad".localized
                        : "Esperando telemetría térmica".localized)
                    .font(.caption.weight(.semibold))
                Text(monitor.isSystemThermalSafetyActive || monitor.isSystemThermalHandoffInProgress
                    ? "macOS informa de un estado térmico crítico".localized
                    : monitor.isAutomaticRecoveryPending
                        ? "Esperando confirmación del controlador".localized
                    : monitor.hasUnavailableFanLimits
                        ? "Esperando mínimos y máximos válidos del SMC".localized
                    : monitor.isPowerTransitionSafetyActive
                        ? "macOS está estabilizando la alimentación".localized
                        : "El control se reanudará cuando la señal sea válida".localized)
                    .font(.caption2)
                    .foregroundStyle(AppPalette.secondaryText)
            }
            Spacer()
        }
        .padding(12)
        .background(
            AppPalette.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(AppPalette.warningText.opacity(0.08))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AppPalette.warningText.opacity(0.24), lineWidth: 0.5)
        }
    }

    private var sensorSummary: some View {
        sectionCard {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Temperaturas".localized)
                ForEach(temperatureMetrics) { metric in
                    HStack(spacing: 8) {
                        Image(systemName: metric.category.systemImage)
                            .symbolRenderingMode(.hierarchical)
                            .frame(width: 16)
                            .foregroundStyle(AppPalette.secondaryText)
                            .accessibilityHidden(true)
                        Text(metric.category.displayName)
                            .lineLimit(1)
                        Spacer()
                        Text(metric.temperature, format: .number.precision(.fractionLength(1)))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(temperatureColor(metric.temperature))
                        Text("°C")
                            .font(.caption2)
                            .foregroundStyle(AppPalette.secondaryText)
                    }
                    .font(.subheadline)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(metric.category.displayName): \(String(format: "%.1f", metric.temperature)) °C")
                }
            }
        }
    }

    private var thermalContributorsSection: some View {
        sectionCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    sectionTitle("Fuentes de carga".localized)
                    Spacer()
                    if monitor.processMonitor.heavyProcessDetected {
                        HStack(spacing: 4) {
                            Image(systemName: "flame.fill")
                                .symbolRenderingMode(.hierarchical)
                                .accessibilityHidden(true)
                            Text("Carga alta".localized)
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(AppPalette.warningText)
                    }
                }

                if !monitor.processMonitor.isEnabled {
                    Text("Monitoreo de apps desactivado".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                } else if monitor.processMonitor.thermalContributors.isEmpty {
                    Text("Sin carga relevante".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                } else {
                    ForEach(monitor.processMonitor.thermalContributors.prefix(3)) { contributor in
                        HStack(spacing: 8) {
                            Text(contributor.name)
                                .font(.subheadline)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer()

                            HStack(spacing: 6) {
                                Text("%d %% CPU".localized(Int((contributor.cpuFraction * 100).rounded())))
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(
                                        monitor.processMonitor.heavyProcessDetected &&
                                        monitor.processMonitor.detectedProcessName == contributor.name
                                            ? AppPalette.warningText
                                            : .primary
                                    )

                                Text("·")
                                    .font(.caption2)
                                    .foregroundStyle(AppPalette.secondaryText)

                                Text("%@ MiB".localized(String(format: "%.0f", contributor.residentMemoryMB)))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(AppPalette.secondaryText)

                                if contributor.likelyGPUWorkload {
                                    Image(systemName: "square.stack.3d.up.fill")
                                        .symbolRenderingMode(.hierarchical)
                                        .font(.caption2)
                                        .foregroundStyle(AppPalette.secondaryText)
                                        .help("Posible trabajo Metal/GPU (inferido)".localized)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(contributorAccessibilityLabel(for: contributor))
                    }
                }
            }
        }
        .help("CPU por árbol de procesos: 100 % equivale a un núcleo y puede superarse. Memoria residente en MiB; puede incluir páginas compartidas. La posible carga GPU se infiere por identidad de la app; no es un porcentaje medido.".localized)
    }

    private func contributorAccessibilityLabel(for contributor: ThermalContributor) -> String {
        let cpuPercent = Int((contributor.cpuFraction * 100).rounded())
        let memMB = String(format: "%.0f", contributor.residentMemoryMB)
        let gpuSuffix = contributor.likelyGPUWorkload ? ", \("Posible trabajo Metal/GPU (inferido)".localized)" : ""
        return "\(contributor.name): \(cpuPercent)% CPU, \(memMB) MiB\(gpuSuffix)"
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                AppDelegate.openDashboard(using: openWindow)
            } label: {
                Label("Abrir panel".localized, systemImage: "macwindow")
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accentFill)
            .foregroundStyle(.white)
            .controlSize(.regular)
            .help("Abrir el panel principal (⌘O)".localized)
            .accessibilityHint("Muestra la ventana principal con todos los controles y sensores".localized)
            .keyboardShortcut("o", modifiers: .command)

            Button {
                AppDelegate.openSettings(using: openSettings)
            } label: {
                Label("Ajustes".localized, systemImage: "gearshape")
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .tint(theme.accent)
            .controlSize(.regular)
            .help("Abrir la ventana de ajustes (⌘,)".localized)
            .accessibilityHint("Abre la configuración de Ventilador".localized)
            .keyboardShortcut(",", modifiers: .command)

            Spacer()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.glass)
            .controlSize(.regular)
            .frame(minWidth: 28, minHeight: 28)
            .help("Salir de Ventilador (⌘Q)".localized)
            .accessibilityLabel("Salir de la aplicación".localized)
            .accessibilityHint("Cierra la aplicación y restablece los ventiladores al control de macOS".localized)
            .tint(.secondary)
            .keyboardShortcut("q", modifiers: .command)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        HStack(spacing: 5) {
            Capsule()
                .fill(theme.accent)
                .frame(width: 3, height: 10)
                .accessibilityHidden(true)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(AppPalette.surface, in: Capsule())
    }

    private func sectionCard<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(12)
            // Keep only the section labels and selected controls solid. The
            // unpainted sections reveal the single native panel material.
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        AppPalette.separator.opacity(contrast == .increased ? 1 : 0.35),
                        lineWidth: contrast == .increased ? 1 : 0.5
                    )
            }
    }

    @ViewBuilder
    private func manualPresetButton(
        _ title: String,
        icon: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        if isSelected {
            Button(action: action) {
                Label(title, systemImage: "checkmark.circle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accentFill)
            .help("Fijar velocidad de ventiladores a \(title)".localized)
            .accessibilityLabel("Fijar velocidad a \(title)".localized)
            .accessibilityHint("Ajusta la velocidad deseada de todos los ventiladores a \(title)".localized)
            .accessibilityAddTraits(.isSelected)
        } else {
            Button(action: action) {
                Label(title, systemImage: icon)
                    .symbolRenderingMode(.hierarchical)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .help("Fijar velocidad de ventiladores a \(title)".localized)
            .accessibilityLabel("Fijar velocidad a \(title)".localized)
            .accessibilityHint("Ajusta la velocidad deseada de todos los ventiladores a \(title)".localized)
        }
    }

    private func applySpeed(_ percentage: Double) {
        HapticFeedback.performAlignment()
        for fan in monitor.fans {
            let rpm = fan.minimumRPM + (fan.maximumRPM - fan.minimumRPM) * percentage
            monitor.setFanTargetRPM(fan.id, rpm: rpm)
        }
    }

    private var smartProfileControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(theme.accent)
                    .font(.subheadline.weight(.semibold))
                Text("Control adaptativo e inteligente".localized)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.accent)
            }
            Text("Regulación continua según telemetría térmica y carga de CPU.".localized)
                .font(.caption)
                .foregroundStyle(AppPalette.secondaryText)
        }
        .padding(.top, 2)
    }

    private var manualControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            CoolingProfilePicker(monitor: monitor, expands: true, fixedSpeedOnly: true) {
                showCreateProfileSheet = true
            }
            sectionTitle("Velocidad".localized)
            ForEach(monitor.fans) { fan in
                let name = fanDisplayName(for: fan)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name)
                        .font(.caption.weight(.medium))
                        .accessibilityHidden(true)
                    ManualRPMInputView(
                        targetRPM: fan.targetRPM ?? fan.controlBaselineRPM,
                        minimumRPM: fan.minimumRPM,
                        maximumRPM: fan.maximumRPM
                    ) { rpm in
                        monitor.setFanTargetRPM(fan.id, rpm: rpm)
                    }
                    ManualFanTargetNotice(status: monitor.manualTargetStatus(for: fan.id))
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(name)
                .disabled(!fanMenuControlState.canActivateProfile || monitor.pendingFanControls.contains(fan.id))
            }
            HStack(spacing: 8) {
                manualPresetButton(
                    "50 %",
                    icon: "gauge.with.dots.needle.50percent",
                    isSelected: MenuBarPresentationPolicy.matchesManualTarget(in: monitor.fans, range: 0.45...0.55)
                ) {
                    applySpeed(0.5)
                }
                manualPresetButton(
                    "Máximo".localized,
                    icon: "wind",
                    isSelected: MenuBarPresentationPolicy.matchesManualTarget(in: monitor.fans, range: 0.95...1)
                ) {
                    applySpeed(1)
                }
            }
            .disabled(!fanMenuControlState.canActivateProfile)
        }
    }

    private var unifiedMode: FanMode? {
        MenuBarPresentationPolicy.unifiedMode(in: monitor.fans)
    }

    private var currentModeChoice: MenuBarModeChoice {
        MenuBarModeChoice(mode: unifiedMode)
    }

    private var fanMenuControlState: FanMenuControlState {
        FanMenuControlState(monitor: monitor)
    }

    private func selectFanMode(_ mode: FanMode) {
        if mode == .auto {
            guard fanMenuControlState.requestAutomatic(using: monitor) else { return }
        } else {
            guard fanMenuControlState.canActivateProfile else { return }
            if mode == .smart {
                guard monitor.activateSmartMode() else { return }
            } else {
                for fan in monitor.fans { monitor.setFanMode(fan.id, mode: mode) }
            }
        }
        HapticFeedback.performAlignment()
    }

    private var temperatureMetrics: [MenuBarTemperatureMetric] {
        MenuBarPresentationPolicy.temperatureMetrics(from: monitor.freshSensors.filter(\.isHardwareChannel))
    }

    private var modeColor: Color {
        switch unifiedMode {
        case .auto, .smart, .gamer, .manual: return theme.accent
        case nil: return .secondary
        }
    }

    private func modeTitle(for mode: FanMode?) -> String {
        switch mode {
        case .auto: return "Auto".localized
        case .smart, .gamer: return "Inteligente".localized
        case .manual: return "Manual".localized
        case nil: return "Mixto".localized
        }
    }

    private func temperatureColor(_ temperature: Double) -> Color {
        SensorVisualPolicy.temperatureTextColor(for: temperature)
    }
}
