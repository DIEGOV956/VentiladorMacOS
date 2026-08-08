import SwiftUI

struct FanProfileEditorView: View {
    @ObservedObject var monitor: FanMonitorService
    @ObservedObject var store: CoolingProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: FanControlProfile

    init(monitor: FanMonitorService) {
        self.monitor = monitor
        self.store = monitor.profileStore
        _draft = State(initialValue: monitor.profileStore.selectedProfile ?? FanControlProfile.builtIns[1])
    }

    private var minRPM: Double {
        monitor.fans.first?.minimumRPM ?? 1200
    }

    private var maxRPM: Double {
        monitor.fans.first?.maximumRPM ?? 6000
    }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Perfiles".localized)
                    .font(.headline)
                    .padding(.horizontal)

                List(store.profiles, selection: Binding(
                    get: { draft.id },
                    set: { id in
                        guard let profile = store.profiles.first(where: { $0.id == id }) else { return }
                        draft = profile
                    }
                )) { profile in
                    Label(profile.name.localized, systemImage: profile.isBuiltIn ? "shield" : "slider.horizontal.3")
                        .tag(profile.id)
                }

                HStack {
                    Button {
                        store.addCustomProfile()
                        if let selected = store.selectedProfile { draft = selected }
                    } label: {
                        Image(systemName: "plus")
                    }
                    Button(role: .destructive) {
                        store.delete(draft)
                        if let selected = store.selectedProfile { draft = selected }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(draft.isBuiltIn)
                    Spacer()
                }
                .padding([.horizontal, .bottom])
            }
            .frame(minWidth: 210, idealWidth: 230)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    TextField("Nombre".localized, text: $draft.name)
                        .font(.title2.weight(.semibold))

                    Picker("Tipo de perfil".localized, selection: Binding(
                        get: { draft.fixedSpeedRPM != nil ? 1 : 0 },
                        set: { type in
                            if type == 1 {
                                draft.fixedSpeedRPM = Int(minRPM + (maxRPM - minRPM) * 0.5)
                            } else {
                                draft.fixedSpeedRPM = nil
                            }
                        }
                    )) {
                        Text("Curva de temperatura / Reglas".localized).tag(0)
                        Text("Velocidad fija (Manual)".localized).tag(1)
                    }
                    .pickerStyle(.segmented)

                    if let fixedSpeed = draft.fixedSpeedRPM {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                LabeledContent("Velocidad".localized) {
                                    Text("\(fixedSpeed) RPM")
                                        .monospacedDigit()
                                        .fontWeight(.semibold)
                                }
                                Slider(
                                    value: Binding(
                                        get: { Double(fixedSpeed) },
                                        set: { draft.fixedSpeedRPM = Int($0) }
                                    ),
                                    in: minRPM...maxRPM,
                                    step: 100
                                )
                            }
                            Text("El ventilador funcionará continuamente a esta velocidad constante, a menos que la temperatura suba a niveles de advertencia de seguridad.".localized)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else {
                        HStack {
                            LabeledContent("Piso".localized) {
                                Text(draft.minimumFraction, format: .percent.precision(.fractionLength(0)))
                                    .monospacedDigit()
                            }
                            Slider(value: $draft.minimumFraction, in: 0...0.6, step: 0.05)
                        }

                        HStack {
                            LabeledContent("Techo".localized) {
                                Text(draft.maximumFraction, format: .percent.precision(.fractionLength(0)))
                                    .monospacedDigit()
                            }
                            Slider(value: $draft.maximumFraction, in: 0.4...1, step: 0.05)
                        }

                        Divider()

                        HStack {
                            Text("Reglas por sensor".localized)
                                .font(.headline)
                            Spacer()
                            Button("Añadir regla".localized, systemImage: "plus") {
                                draft.rules.append(Self.newRule())
                            }
                        }

                        ForEach($draft.rules) { $rule in
                            ruleEditor(rule: $rule)
                        }
                    }
                }
                .padding(24)
            }
            .frame(minWidth: 560)
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("La regla que solicite más refrigeración tiene prioridad.".localized)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cerrar".localized) { dismiss() }
                Button("Guardar".localized) {
                    store.update(draft)
                    monitor.activateProfile(draft)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
            .background(.bar)
        }
        .frame(width: 880, height: 680)
    }

    private func ruleEditor(rule: Binding<SensorFanRule>) -> some View {
        let boundRule = rule.wrappedValue
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle("", isOn: rule.isEnabled)
                    .labelsHidden()
                TextField("Nombre de la regla".localized, text: rule.name)
                    .font(.headline)
                Spacer()
                Button(role: .destructive) {
                    draft.rules.removeAll { $0.id == boundRule.id }
                } label: {
                    Image(systemName: "trash")
                }
            }

            Picker("Fuente".localized, selection: rule.source) {
                ForEach(SensorRuleSource.allCases, id: \.self) { source in
                    Text(source.displayName.localized).tag(source)
                }
            }

            if rule.wrappedValue.source == .category {
                Picker("Categoría".localized, selection: Binding(
                    get: { rule.wrappedValue.sourceID ?? SensorCategory.cpu.rawValue },
                    set: { rule.wrappedValue.sourceID = $0 }
                )) {
                    ForEach(SensorCategory.allCases, id: \.self) { category in
                        Text(category.displayName.localized).tag(category.rawValue)
                    }
                }
            } else if rule.wrappedValue.source == .sensor {
                TextField("Clave SMC del sensor, por ejemplo Tp0T".localized, text: Binding(
                    get: { rule.wrappedValue.sourceID ?? "" },
                    set: { rule.wrappedValue.sourceID = $0 }
                ))
            }

            Text("Curva temperatura → ventilador".localized)
                .font(.subheadline.weight(.semibold))

            ForEach(rule.wrappedValue.curve.indices, id: \.self) { pointIndex in
                let point = Binding<ThermalCurvePoint>(
                    get: { rule.wrappedValue.curve[pointIndex] },
                    set: { rule.wrappedValue.curve[pointIndex] = $0 }
                )
                HStack(spacing: 12) {
                    Text("\(Int(point.wrappedValue.temperature)) °C")
                        .monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                    Slider(value: point.temperature, in: 25...100, step: 1)
                    Text(point.wrappedValue.fanFraction, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 45, alignment: .trailing)
                    Slider(value: point.fanFraction, in: 0...1, step: 0.05)
                    Button {
                        let pointID = point.wrappedValue.id
                        rule.wrappedValue.curve.removeAll { $0.id == pointID }
                    } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.plain)
                }
            }

            Button("Añadir punto".localized, systemImage: "plus") {
                let last = rule.wrappedValue.curve.max(by: { $0.temperature < $1.temperature })
                rule.wrappedValue.curve.append(
                    ThermalCurvePoint(
                        temperature: min((last?.temperature ?? 50) + 5, 100),
                        fanFraction: min((last?.fanFraction ?? 0.4) + 0.1, 1)
                    )
                )
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 14))
    }

    private static func newRule() -> SensorFanRule {
        SensorFanRule(
            name: "Nueva regla",
            source: .category,
            sourceID: SensorCategory.cpu.rawValue,
            curve: [
                .init(temperature: 45, fanFraction: 0.1),
                .init(temperature: 65, fanFraction: 0.5),
                .init(temperature: 85, fanFraction: 1)
            ]
        )
    }
}

struct ThermalAlertsSettings: View {
    @ObservedObject var service: ThermalAlertService

    var body: some View {
        Toggle("Alertas térmicas", isOn: $service.isEnabled)
        if service.isEnabled {
            LabeledContent("Avisar desde \(Int(service.threshold)) °C") {
                Slider(value: $service.threshold, in: 65...100, step: 1)
                    .frame(width: 230)
            }
            if service.authorizationStatus != .authorized {
                Button("Permitir notificaciones") { service.requestAuthorization() }
            }
        }
    }
}

extension ThermalAlertsSettings {
    static func content(service: ThermalAlertService) -> some View {
        ThermalAlertsSettings(service: service)
    }
}

struct SignedUpdateSettings: View {
    @ObservedObject var service: SignedUpdateService

    var body: some View {
        LabeledContent("Actualizaciones") {
            Label(service.state.label, systemImage: stateIcon)
                .foregroundStyle(stateColor)
        }
        HStack {
            Button("Buscar actualización") { service.checkForUpdates() }
                .disabled(service.state == .checking || service.state == .downloading)
            if service.availableManifest != nil {
                Button("Descargar y verificar") { service.downloadVerifiedUpdate() }
                    .buttonStyle(.borderedProminent)
            }
        }
        Text("El manifiesto se valida con Ed25519; el DMG se acepta solo si coinciden SHA-256 y Developer ID.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var stateIcon: String {
        switch service.state {
        case .current, .ready: "checkmark.seal.fill"
        case .failed: "xmark.shield.fill"
        case .available: "arrow.down.circle.fill"
        case .checking, .downloading: "hourglass"
        case .disabled: "lock.slash"
        case .idle: "arrow.triangle.2.circlepath"
        }
    }

    private var stateColor: Color {
        switch service.state {
        case .current, .ready: .green
        case .failed: .red
        case .available: .blue
        case .disabled: .secondary
        default: .primary
        }
    }
}
