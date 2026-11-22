// FanCardView.swift
// Balanced Control Deck fan card with macOS 27 Liquid Glass aesthetics.

import SwiftUI

struct FanCardView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let fan: Fan
    let canControl: Bool
    let isApplying: Bool
    let onModeChanged: (FanMode) -> Void
    let onTargetRPMChanged: (Double) -> Void
    var onThermalBindingChanged: ((FanThermalSourceBinding) -> Void)? = nil
    var allowsLiveAnimation: Bool = true
    var manualTargetStatus: ManualFanTargetStatus? = nil
    var isFanTestRunning: Bool = false

    @ObservedObject private var langManager = LanguageManager.shared
    @State private var sliderValue: Double = 0

    private var fanRange: ClosedRange<Double> {
        // SwiftUI still constructs a disabled slider. Never build a range
        // from unvalidated SMC values; this fallback is presentation only.
        guard fan.hasValidatedRPMRange else { return 0...1 }
        return fan.minimumRPM...fan.maximumRPM
    }

    private var normalizedSpeed: Double {
        min(max(fan.speedPercentage, 0), 1)
    }

    private var displayName: String {
        let lowered = fan.name.lowercased()
        if lowered.contains("left") || lowered.contains("izquierdo") || fan.id == 0 {
            return "Izquierdo".localized
        }
        if lowered.contains("right") || lowered.contains("derecho") || fan.id == 1 {
            return "Derecho".localized
        }
        return fan.name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header

            HStack(spacing: 14) {
                Gauge(value: normalizedSpeed, in: 0...1) {
                    Text("Velocidad".localized)
                } currentValueLabel: {
                    VStack(spacing: -1) {
                        if fan.isStopped && fan.mode == .auto {
                            Image(systemName: "pause.fill")
                                .font(.caption.weight(.bold))
                            Text("DETENIDO".localized)
                                .font(.system(size: 10, weight: .bold, design: .default))
                                .tracking(0.5)
                                .foregroundStyle(AppPalette.secondaryText)
                        } else {
                            Text(fan.actualRPM, format: .number.precision(.fractionLength(0)))
                                .font(.system(size: 20, weight: .semibold, design: .default))
                                .monospacedDigit()
                                .contentTransition(.numericText(value: fan.actualRPM))
                            Text("RPM")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(AppPalette.secondaryText)
                        }
                    }
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(theme.accent)
                .frame(width: 80, height: 80)
                .accessibilityLabel("Velocidad actual".localized)
                .accessibilityValue("\(fan.actualRPM.safeInt) \("revoluciones por minuto".localized)")

                VStack(spacing: 5) {
                    metricRow("Mínimo".localized, value: fan.minimumRPM, available: fan.hasValidatedRPMRange)
                    metricRow("Actual".localized, value: fan.actualRPM, emphasized: true)
                    metricRow("Máximo".localized, value: fan.maximumRPM, available: fan.hasValidatedRPMRange)
                }
                .frame(maxWidth: .infinity)
            }

            FanModeSelector(
                mode: fan.mode,
                canActivate: canControl && !isApplying && !isFanTestRunning,
                canRequestAutomatic: true
            ) { newMode in
                HapticFeedback.performAlignment()
                onModeChanged(newMode)
            }
            .controlSize(.regular)
            .accessibilityLabel("Modo para %@".localized(displayName))
            .accessibilityHint("Selecciona quién controla este ventilador".localized)
            .help("Selecciona el modo de control para este ventilador".localized)

            if fan.mode == .smart || fan.mode == .gamer {
                DisclosureGroup {
                    Picker("Temperatura que guía la respuesta".localized, selection: Binding(
                        get: { fan.thermalSourceBinding },
                        set: { binding in
                            HapticFeedback.performAlignment()
                            onThermalBindingChanged?(binding)
                        }
                    )) {
                        ForEach(FanThermalSourceBinding.allCases, id: \.self) { binding in
                            Label(binding.displayName, systemImage: binding.systemImage).tag(binding)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Temperatura que guía la respuesta".localized)
                    .disabled(!canControl || isApplying || isFanTestRunning || onThermalBindingChanged == nil)
                    Text(fan.thermalSourceBinding.explanation)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } label: {
                    HStack {
                        Text("Temperatura de referencia".localized)
                        Spacer()
                        Text(fan.thermalSourceBinding.shortTitle)
                            .foregroundStyle(AppPalette.secondaryText)
                    }
                    .font(.caption)
                }
                .padding(.top, 2)
                .help("Cambia la señal térmica usada por este ventilador; no asigna núcleos ni tareas al procesador.".localized)
            }

            if fan.mode == .manual {
                if fan.hasValidatedRPMRange {
                    ManualFanTargetNotice(status: manualTargetStatus)
                    manualControls
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    Label("Límites de RPM no disponibles".localized, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(AppPalette.warningText)
                }
            }
        }
        .padding(12)
        .background(
            AppPalette.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AppPalette.separator.opacity(0.5), lineWidth: 1)
        )
        .tint(theme.accent)
        .onAppear(perform: synchronizeSlider)
        .onChange(of: fan.targetRPM) { _, _ in synchronizeSlider() }
        .onChange(of: fan.actualRPM) { _, _ in
            if fan.mode != .manual { synchronizeSlider() }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: fan.mode)
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 8) {
            DynamicHalftoneFanView(
                rpm: fan.actualRPM,
                maxRPM: fan.maximumRPM,
                isStopped: fan.isStopped,
                color: theme.accent,
                size: 20,
                allowsLiveAnimation: allowsLiveAnimation
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(displayName)
                    .font(.headline)
                Text(statusDescription)
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
            }

            Spacer()

            if isApplying {
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Aplicando".localized)
                }
                .font(.caption)
                .foregroundStyle(AppPalette.secondaryText)
            } else {
                Label {
                    Text(badgeText)
                        .foregroundStyle(canControl ? theme.accent : AppPalette.secondaryText)
                } icon: {
                    Image(systemName: canControl ? modeIcon : "lock.fill")
                        .foregroundStyle(canControl ? theme.accent : AppPalette.secondaryText)
                }
                    .font(.caption.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
                    .contentTransition(.symbolEffect(.replace))
                    .help("Estado de control: %@".localized(badgeText))
            }
        }
    }

    private var manualControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            ManualRPMInputView(
                targetRPM: fan.targetRPM ?? fan.controlBaselineRPM,
                minimumRPM: fan.minimumRPM,
                maximumRPM: fan.maximumRPM,
                onApply: onTargetRPMChanged
            )
            .disabled(!canControl || isApplying)

            HStack(alignment: .firstTextBaseline) {
                Text("Velocidad deseada".localized)
                    .font(.subheadline)
                Spacer()
                Text(sliderValue, format: .number.precision(.fractionLength(0)))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(theme.accent)
                Text("RPM")
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
            }

            HStack(spacing: 8) {
                Slider(
                    value: $sliderValue,
                    in: fanRange,
                    step: 50,
                    onEditingChanged: { editing in
                        if !editing && canControl && !isApplying && fan.hasValidatedRPMRange {
                            HapticFeedback.performAlignment()
                            onTargetRPMChanged(sliderValue)
                        }
                    }
                )
                .tint(theme.accent)
                .accessibilityLabel("Velocidad manual del ventilador".localized)
                .accessibilityValue("\(sliderValue.safeInt) RPM")
                .accessibilityHint("Desliza para ajustar la velocidad deseada en RPM".localized)
                .help("Ajusta la velocidad deseada del ventilador en RPM".localized)

                Button("50 %") {
                    HapticFeedback.performAlignment()
                    let half = fan.minimumRPM + (fan.maximumRPM - fan.minimumRPM) * 0.5
                    sliderValue = half
                    onTargetRPMChanged(half)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("50 por ciento".localized)
                .accessibilityHint("Ajusta la velocidad del ventilador al 50 por ciento".localized)
                .help("Fijar velocidad al 50 % del rango disponible".localized)

                Button("Máx".localized, systemImage: "wind") {
                    HapticFeedback.performAlignment()
                    sliderValue = fan.maximumRPM
                    onTargetRPMChanged(fan.maximumRPM)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accentFill)
                .controlSize(.small)
                .symbolRenderingMode(.hierarchical)
                .accessibilityLabel("Velocidad máxima".localized)
                .accessibilityHint("Ajusta el ventilador al máximo de revoluciones por minuto".localized)
                .help("Fijar velocidad al máximo permitido por el SMC".localized)
            }
            .disabled(!canControl || isApplying || isFanTestRunning || !fan.hasValidatedRPMRange)

        }
    }

    private var badgeText: String {
        if !canControl { return "Solo lectura".localized }
        return fan.statusText.localized
    }

    private var statusDescription: String {
        if let target = fan.targetRPM, fan.mode != .auto {
            if fan.mode == .manual { return "Solicitado: %d RPM".localized(target.safeInt) }
            return "Objetivo: %d RPM".localized(target.safeInt)
        }
        return fan.isStopped ? "Detenido por macOS".localized : "Gestionado por macOS".localized
    }

    private var modeIcon: String {
        switch fan.mode {
        case .auto: return "arrow.triangle.2.circlepath"
        case .smart: return "sparkles"
        case .gamer: return "gamecontroller"
        case .manual: return "slider.horizontal.3"
        }
    }

    private func metricRow(_ label: String, value: Double, emphasized: Bool = false, available: Bool = true) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(AppPalette.secondaryText)
            Spacer()
            if (label == "Actual".localized || label == "Actual") && fan.isStopped && fan.mode == .auto {
                Text("Detenido".localized)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppPalette.secondaryText)
            } else {
                Text(available && value.isFinite ? String(format: "%.0f", value) : "—")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(emphasized ? theme.accent : .primary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            (label == "Actual".localized || label == "Actual") && fan.isStopped && fan.mode == .auto
                ? "\(label): \("Detenido por macOS".localized)"
                : "\(label): \(available && value.isFinite ? "\(value.safeInt) RPM" : "No disponible".localized)"
        )
    }

    private func synchronizeSlider() {
        let value = fan.targetRPM ?? fan.actualRPM
        sliderValue = value.isFinite
            ? min(max(value, fanRange.lowerBound), fanRange.upperBound)
            : fanRange.lowerBound
    }
}
