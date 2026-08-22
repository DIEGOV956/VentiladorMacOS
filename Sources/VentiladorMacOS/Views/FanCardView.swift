// FanCardView.swift
// Balanced Control Deck fan card with macOS 27 Liquid Glass aesthetics.

import SwiftUI

struct FanCardView: View {
    let fan: Fan
    let canControl: Bool
    let isApplying: Bool
    @ObservedObject var profileStore: CoolingProfileStore
    let onModeChanged: (FanMode) -> Void
    let onTargetRPMChanged: (Double) -> Void
    var onProfileActivated: ((FanControlProfile) -> Void)? = nil

    @ObservedObject private var langManager = LanguageManager.shared
    @State private var sliderValue: Double = 0

    private var fanRange: ClosedRange<Double> {
        fan.minimumRPM...max(fan.maximumRPM, fan.minimumRPM + 1)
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
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(fan.actualRPM, format: .number.precision(.fractionLength(0)))
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText(value: fan.actualRPM))
                            Text("RPM")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(speedColor)
                .frame(width: 80, height: 80)
                .accessibilityLabel("Velocidad actual".localized)
                .accessibilityValue("\(fan.actualRPM.safeInt) \("revoluciones por minuto".localized)")

                VStack(spacing: 5) {
                    metricRow("Mínimo".localized, value: fan.minimumRPM)
                    metricRow("Actual".localized, value: fan.actualRPM, emphasized: true)
                    metricRow("Máximo".localized, value: fan.maximumRPM)
                }
                .frame(maxWidth: .infinity)
            }

            Picker("Modo".localized, selection: Binding(
                get: { fan.mode == .gamer ? .smart : fan.mode },
                set: { newMode in
                    Task { @MainActor in onModeChanged(newMode) }
                }
            )) {
                Text("Auto".localized).tag(FanMode.auto)
                Text("Inteligente".localized).tag(FanMode.smart)
                Text("Manual".localized).tag(FanMode.manual)
            }
            .pickerStyle(.segmented)
            .disabled(!canControl || isApplying)
            .accessibilityHint("Selecciona quién controla este ventilador".localized)

            if fan.mode == .manual {
                manualControls
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear(perform: synchronizeSlider)
        .onChange(of: fan.targetRPM) { _, _ in synchronizeSlider() }
        .onChange(of: fan.actualRPM) { _, _ in
            if fan.mode != .manual { synchronizeSlider() }
        }
        .animation(.snappy(duration: 0.25), value: fan.mode)
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "fan.fill")
                .font(.system(size: 14, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(speedColor)

            VStack(alignment: .leading, spacing: 1) {
                Text(displayName)
                    .font(.headline)
                Text(statusDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if isApplying {
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Aplicando".localized)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Label(badgeText, systemImage: canControl ? modeIcon : "lock.fill")
                    .font(.caption.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(canControl ? modeColor : .secondary)
            }
        }
    }

    private var manualControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text("Velocidad deseada".localized)
                    .font(.subheadline)
                Spacer()
                Text(sliderValue, format: .number.precision(.fractionLength(0)))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.orange)
                Text("RPM")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Slider(
                    value: $sliderValue,
                    in: fanRange,
                    step: 50,
                    onEditingChanged: { editing in
                        if !editing { onTargetRPMChanged(sliderValue) }
                    }
                )
                .tint(.orange)

                Button("50 %") {
                    let half = fan.minimumRPM + (fan.maximumRPM - fan.minimumRPM) * 0.5
                    sliderValue = half
                    onTargetRPMChanged(half)
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                Button("Máx".localized, systemImage: "wind") {
                    sliderValue = fan.maximumRPM
                    onTargetRPMChanged(fan.maximumRPM)
                }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .controlSize(.small)
            }
            .disabled(!canControl || isApplying)

            if !profileStore.fixedSpeedProfiles.isEmpty {
                HStack(spacing: 6) {
                    ForEach(profileStore.fixedSpeedProfiles) { profile in
                        let isSelected = profileStore.selectedProfileID == profile.id
                        Button {
                            profileStore.selectedProfileID = profile.id
                            onProfileActivated?(profile)
                            if let rpm = profile.fixedSpeedRPM {
                                sliderValue = Double(rpm)
                                onTargetRPMChanged(Double(rpm))
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(profile.name.localized)
                                if let rpm = profile.fixedSpeedRPM {
                                    Text("(\(rpm))")
                                        .font(.system(size: 8.5))
                                }
                            }
                            .font(.system(size: 9.5, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .foregroundStyle(isSelected ? Color.orange : Color.secondary)
                        }
                        .buttonStyle(.glass(.regular.tint(isSelected ? Color.orange.opacity(0.2) : nil)))
                    }
                }
            }
        }
    }

    private var badgeText: String {
        if !canControl { return "Solo lectura".localized }
        return fan.statusText.localized
    }

    private var statusDescription: String {
        if let target = fan.targetRPM, fan.mode != .auto {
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

    private var modeColor: Color {
        switch fan.mode {
        case .auto: return .blue
        case .smart: return .purple
        case .gamer: return .pink
        case .manual: return .orange
        }
    }

    private var speedColor: Color {
        switch normalizedSpeed {
        case ..<0.5: .cyan
        case ..<0.8: .orange
        default: .red
        }
    }

    private func metricRow(_ label: String, value: Double, emphasized: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            if (label == "Actual".localized || label == "Actual") && fan.isStopped && fan.mode == .auto {
                Text("Detenido".localized)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            } else {
                Text(value, format: .number.precision(.fractionLength(0)))
                    .font(.subheadline.weight(emphasized ? .bold : .semibold))
                    .monospacedDigit()
                    .foregroundStyle(emphasized ? speedColor : .primary)
            }
        }
    }

    private func synchronizeSlider() {
        let value = fan.targetRPM ?? fan.actualRPM
        sliderValue = min(max(value, fanRange.lowerBound), fanRange.upperBound)
    }
}
