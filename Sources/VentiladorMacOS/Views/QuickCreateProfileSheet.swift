// QuickCreateProfileSheet.swift
// Dedicated modal sheet to quickly create and save custom profiles (Intelligent 2-point curve or fixed-speed).

import SwiftUI

enum QuickProfileType: Int, Identifiable, CaseIterable {
    case twoPointCurve = 0
    case fixedSpeed = 1

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .twoPointCurve: return "Curva Inteligente por Sensor".localized
        case .fixedSpeed: return "Velocidad Fija (RPM)".localized
        }
    }
}

struct QuickCreateProfileSheet: View {
    @ObservedObject var monitor: FanMonitorService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @ObservedObject private var store: CoolingProfileStore

    @State private var profileType: QuickProfileType
    @State private var profileName: String = ""
    @State private var generatedProfileName = ""
    @State private var targetRPM: Double = 3000
    @State private var savedProfile: FanControlProfile?
    @FocusState private var nameIsFocused: Bool

    // 2-point adaptive curve parameters with AI assistance
    @State private var sensorSource: SensorRuleSource = .hottest
    @State private var selectedSensorID: String = ""
    @State private var minTemp: Double = 45.0
    @State private var maxTemp: Double = 80.0
    @State private var useSmoothSpline: Bool = true

    init(monitor: FanMonitorService, initialType: QuickProfileType = .twoPointCurve) {
        self.monitor = monitor
        self.store = monitor.profileStore
        self._profileType = State(initialValue: initialType)
    }

    private var rpmRange: ClosedRange<Double>? {
        ProfileEditingPolicy.sharedRPMRange(for: monitor.fans)
    }

    private var minRPM: Double { rpmRange?.lowerBound ?? 0 }
    private var maxRPM: Double { rpmRange?.upperBound ?? 0 }

    private var selectedSensorIsAvailable: Bool {
        monitor.freshSensors.contains { $0.id == selectedSensorID }
    }

    private var canSave: Bool {
        if savedProfile != nil { return true }
        guard !profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              store.canCreateProfile else { return false }
        if profileType == .fixedSpeed {
            return ProfileEditingPolicy.fixedRPM(targetRPM, range: rpmRange) != nil
        }
        return minTemp.isFinite && maxTemp.isFinite && maxTemp >= minTemp + 5 &&
            (sensorSource != .sensor || selectedSensorIsAvailable)
    }

    private var minimumTemperature: Binding<Double> {
        Binding(
            get: { ProfileEditingPolicy.twoPointTemperatures(minimum: minTemp, maximum: maxTemp).minimum },
            set: { value in
                let range = ProfileEditingPolicy.twoPointTemperatures(minimum: value, maximum: maxTemp)
                minTemp = range.minimum
                maxTemp = range.maximum
            }
        )
    }

    private var maximumTemperature: Binding<Double> {
        Binding(
            get: { ProfileEditingPolicy.twoPointTemperatures(minimum: minTemp, maximum: maxTemp).maximum },
            set: { value in
                let upper = ProfileEditingPolicy.clamped(value, to: ProfileEditingPolicy.maximumTemperatureRange, fallback: 80)
                let range = ProfileEditingPolicy.twoPointTemperatures(minimum: min(minTemp, upper - 5), maximum: upper)
                minTemp = range.minimum
                maxTemp = range.maximum
            }
        )
    }

    private func synchronizeRPM() {
        guard let rpmRange else { return }
        targetRPM = ProfileEditingPolicy.clamped(targetRPM, to: rpmRange, fallback: rpmRange.lowerBound)
    }

    var body: some View {
        VStack(spacing: 16) {
            // Header
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(theme.subtleFill)
                    Image(systemName: profileType == .twoPointCurve ? "chart.xyaxis.line" : "slider.horizontal.3")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(theme.accent)
                        .accessibilityHidden(true)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Crear Perfil Personalizado".localized)
                        .font(.headline.weight(.bold))
                    Text(profileType == .twoPointCurve
                        ? "Curva adaptativa de 2 puntos con rango sugerido".localized
                        : "Guarda la velocidad y nombre de perfil que tú quieras".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }
                Spacer()
            }

            Picker("Tipo de ajuste".localized, selection: $profileType) {
                ForEach(QuickProfileType.allCases) { type in
                    Text(type.title).tag(type)
                }
            }
            .pickerStyle(.segmented)
            .tint(theme.accentFill)
            .disabled(savedProfile != nil)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Name Field
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Nombre del perfil".localized)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppPalette.secondaryText)

                        TextField(profileType == .twoPointCurve ? "Ej: Curva Suave 45-80°C, Silencio CPU...".localized : "Ej: Oficina 3000 RPM, Render 5000 RPM...".localized, text: $profileName)
                            .textFieldStyle(.roundedBorder)
                            .font(.body)
                            .help("Introduce un nombre descriptivo para identificar tu perfil".localized)
                            .accessibilityLabel("Nombre del perfil".localized)
                            .focused($nameIsFocused)
                    }

                    if profileType == .twoPointCurve {
                        // Adaptive 2-Point Curve with AI assistance
                        VStack(alignment: .leading, spacing: 12) {
                            // Sensor Selector & AI Suggestion Button
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Sensor objetivo".localized)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppPalette.secondaryText)
                                    Spacer()
                                    Button {
                                        let suggested = monitor.suggestIntelligentTwoPointRange(
                                            sensorID: sensorSource == .sensor ? selectedSensorID : nil
                                        )
                                        let range = ProfileEditingPolicy.twoPointTemperatures(minimum: suggested.minTemp, maximum: suggested.maxTemp)
                                        minTemp = range.minimum
                                        maxTemp = range.maximum
                                        updateDefaultName()
                                        HapticFeedback.performAlignment()
                                    } label: {
                                        Label("Sugerir rango térmico".localized, systemImage: "sparkles")
                                            .font(.caption2.weight(.medium))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    .help("Sugiere un rango inicial según la temperatura actual y la fuente de energía; puedes ajustarlo".localized)
                                }

                                Picker("Sensor objetivo".localized, selection: $sensorSource) {
                                    Text("\("El sensor más caliente (Recomendado)".localized) · \("Calculado".localized)").tag(SensorRuleSource.hottest)
                                    Text("\("Temperatura compuesta".localized) · \("Calculado".localized)").tag(SensorRuleSource.composite)
                                    Text("Sensor individual".localized).tag(SensorRuleSource.sensor)
                                }
                                .labelsHidden()

                                if sensorSource == .sensor {
                                    Picker("Selecciona sensor".localized, selection: $selectedSensorID) {
                                        if !selectedSensorIsAvailable {
                                            Text(selectedSensorID.isEmpty ? "Elige un sensor...".localized : "Sensor no disponible: %@".localized(selectedSensorID))
                                                .tag(selectedSensorID)
                                        }
                                        ForEach(monitor.freshSensors) { sensor in
                                            Text("\(sensor.name) · \(sensor.origin.displayName.localized) (\(sensor.formattedTemperature))")
                                                .tag(sensor.id)
                                                .help(sensor.id)
                                        }
                                    }
                                }
                            }

                            // Tmin and Tmax sliders
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Temperatura de inicio (Aceleración):".localized)
                                        .font(.caption.weight(.medium))
                                    Spacer()
                                    Text("\(minTemp.safeInt) °C")
                                        .monospacedDigit()
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.primary)
                                }
                                Slider(value: minimumTemperature, in: ProfileEditingPolicy.minimumTemperatureRange, step: 1)
                                    .accessibilityLabel("Temperatura de inicio (Aceleración):".localized)
                                    .accessibilityValue("\(minTemp.safeInt) °C")

                                HStack {
                                    Text("Temperatura máxima (100% RPM):".localized)
                                        .font(.caption.weight(.medium))
                                    Spacer()
                                    Text("\(maxTemp.safeInt) °C")
                                        .monospacedDigit()
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.primary)
                                }
                                Slider(value: maximumTemperature, in: ProfileEditingPolicy.maximumTemperatureRange, step: 1)
                                    .accessibilityLabel("Temperatura máxima (100% RPM):".localized)
                                    .accessibilityValue("\(maxTemp.safeInt) °C")
                            }

                            Toggle("Suavizado acústico inteligente (Curva S Anti-Hunting)".localized, isOn: $useSmoothSpline)
                                .font(.caption)
                                .help("Aplica interpolación cúbica continua Hermite para evitar saltos bruscos y fluctuación acústica".localized)

                            Text("El ventilador iniciará la aceleración a los %d°C y alcanzará la máxima potencia a los %d°C.".localized(minTemp.safeInt, maxTemp.safeInt))
                                .font(.caption2)
                                .foregroundStyle(AppPalette.secondaryText)
                        }
                        .padding(14)
                        .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AppPalette.separator, lineWidth: 1))
                    } else {
                        // A global fixed RPM must be supported by every fan.
                        if let rpmRange {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Velocidad Constante".localized)
                                    .font(.subheadline.weight(.semibold))

                                Spacer()

                                HStack(spacing: 4) {
                                    Text("\(targetRPM.safeInt)")
                                        .font(.title2.weight(.semibold))
                                        .monospacedDigit()
                                        .contentTransition(.numericText(value: targetRPM))
                                        .foregroundStyle(.primary)
                                    Text("RPM")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppPalette.secondaryText)
                                }
                            }

                            if rpmRange.lowerBound < rpmRange.upperBound {
                                Slider(value: Binding(
                                    get: { ProfileEditingPolicy.clamped(targetRPM, to: rpmRange, fallback: rpmRange.lowerBound) },
                                    set: { targetRPM = ProfileEditingPolicy.clamped($0, to: rpmRange, fallback: rpmRange.lowerBound) }
                                ), in: rpmRange, step: 1)
                                    .tint(theme.accent)
                                    .accessibilityLabel("Velocidad de ventilador en RPM".localized)
                                    .accessibilityValue("\(targetRPM.safeInt) RPM")
                            }

                            HStack {
                                Text("Mín: \(minRPM.safeInt) RPM")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(AppPalette.secondaryText)
                                Spacer()
                                Text("Máx: \(maxRPM.safeInt) RPM")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(AppPalette.secondaryText)
                            }
                        }
                        .padding(14)
                        .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AppPalette.separator, lineWidth: 1))
                        } else {
                            Label("No hay un rango de RPM común y validado para todos los ventiladores.".localized, systemImage: "info.circle")
                                .font(.caption)
                                .foregroundStyle(AppPalette.secondaryText)
                        }
                    }
                }
            }
            .disabled(savedProfile != nil)

            Spacer()

            if savedProfile != nil {
                Label("Perfil guardado. No se inició la activación; revisa el acceso y los ventiladores.".localized, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(AppPalette.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
            } else if !store.canCreateProfile {
                Label("Límite de perfiles alcanzado. Elimina un perfil personalizado para crear otro.".localized, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label("Introduce un nombre para el perfil.".localized, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
            } else if profileType == .twoPointCurve && sensorSource == .sensor && !selectedSensorIsAvailable {
                Label("Selecciona un sensor disponible para las reglas activas.".localized, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(AppPalette.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Actions
            HStack(spacing: 12) {
                Button((savedProfile == nil ? "Cancelar" : "Cerrar").localized) {
                    dismiss()
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    saveProfile()
                } label: {
                    Label((savedProfile == nil ? "Guardar y activar" : "Activar").localized, systemImage: "checkmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accentFill)
                .foregroundStyle(.white)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(22)
        .frame(width: 520, height: 550)
        .background(AppPalette.surface)
        .tint(theme.accent)
        .onAppear {
            nameIsFocused = true
            synchronizeRPM()
            if let firstSensor = monitor.freshSensors.first {
                selectedSensorID = firstSensor.id
            }
            updateDefaultName()
        }
        .onChange(of: profileType) { _, _ in
            synchronizeRPM()
            updateDefaultName()
        }
        .onChange(of: rpmRange) { _, _ in synchronizeRPM() }
        .onChange(of: minTemp) { _, _ in updateDefaultName() }
        .onChange(of: maxTemp) { _, _ in updateDefaultName() }
        .onChange(of: targetRPM) { _, _ in updateDefaultName() }
        .onChange(of: monitor.freshSensors.map(\.id)) { _, _ in
            if selectedSensorID.isEmpty, let firstSensor = monitor.freshSensors.first {
                selectedSensorID = firstSensor.id
            }
        }
    }

    private func updateDefaultName() {
        if profileName.isEmpty || profileName == generatedProfileName {
            if profileType == .twoPointCurve {
                profileName = "Curva \(minTemp.safeInt)°-\(maxTemp.safeInt)°C"
            } else {
                profileName = "Perfil \(targetRPM.safeInt) RPM"
            }
            generatedProfileName = profileName
        }
    }

    private func saveProfile() {
        if let savedProfile {
            if monitor.activateProfile(savedProfile) { dismiss() }
            return
        }
        let name = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSave else { return }

        let created: FanControlProfile?
        if profileType == .twoPointCurve {
            created = store.addLinearTwoPointProfile(
                name: name,
                source: sensorSource,
                sourceID: sensorSource == .sensor ? selectedSensorID : nil,
                minTemp: minTemp,
                maxTemp: maxTemp,
                interpolationMode: useSmoothSpline ? .intelligentSpline : .linear,
                selectOnCreate: false
            )
        } else {
            guard let rpm = ProfileEditingPolicy.fixedRPM(targetRPM, range: rpmRange) else { return }
            created = store.addFixedSpeedProfile(
                name: name,
                rpm: rpm,
                selectOnCreate: false
            )
        }

        guard let created else { return }
        HapticFeedback.performAlignment()
        if monitor.activateProfile(created) {
            dismiss()
        } else {
            savedProfile = created
            nameIsFocused = false
        }
    }
}
