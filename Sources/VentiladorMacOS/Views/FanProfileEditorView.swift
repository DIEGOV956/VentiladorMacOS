import SwiftUI

struct FanProfileEditorView: View {
    @ObservedObject var monitor: FanMonitorService
    @ObservedObject var store: CoolingProfileStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var draft: FanControlProfile
    @State private var savedDraft: FanControlProfile
    @State private var curveMode: Int = 0
    @State private var saveFeedback: String?
    @State private var pendingAction: EditorAction?

    private enum EditorAction {
        case close, create, delete, convertToTwoPoint
        case select(UUID)
    }

    init(monitor: FanMonitorService) {
        self.monitor = monitor
        self.store = monitor.profileStore
        let initial = monitor.profileStore.selectedProfile ?? FanControlProfile.unifiedIntelligent
        _draft = State(initialValue: initial)
        _savedDraft = State(initialValue: initial)
        _curveMode = State(initialValue: Self.usesTwoPointEditor(initial) ? 0 : 1)
    }

    private var rpmRange: ClosedRange<Double>? {
        ProfileEditingPolicy.sharedRPMRange(for: monitor.fans)
    }

    private var visibleProfiles: [FanControlProfile] {
        store.adaptiveProfiles + store.fixedSpeedProfiles
    }

    private var missingSensorIDs: Set<String> {
        ProfileEditingPolicy.missingSensorIDs(in: draft, availableSensorIDs: Set(monitor.freshSensors.map(\.id)))
    }

    private var canSave: Bool {
        guard !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if let rpm = draft.fixedSpeedRPM {
            return ProfileEditingPolicy.fixedRPM(Double(rpm), range: rpmRange) != nil
        }
        let rules = draft.rules.filter(\.isEnabled)
        return !rules.isEmpty && missingSensorIDs.isEmpty && rules.allSatisfy { rule in
            (rule.source != .category || SensorCategory(rawValue: rule.sourceID ?? "") != nil) &&
            !rule.curve.isEmpty && rule.curve.allSatisfy { point in
                point.temperature.isFinite && ProfileEditingPolicy.curveTemperatureRange.contains(point.temperature) &&
                point.fanFraction.isFinite && (0...1).contains(point.fanFraction)
            }
        }
    }

    private func loadDraft(_ profile: FanControlProfile) {
        draft = profile
        savedDraft = profile
        saveFeedback = nil
        curveMode = Self.usesTwoPointEditor(profile) ? 0 : 1
    }

    private var hasUnsavedChanges: Bool { !draft.isBuiltIn && draft != savedDraft }

    private func request(_ action: EditorAction) {
        if hasUnsavedChanges { pendingAction = action }
        else { perform(action) }
    }

    private func perform(_ action: EditorAction) {
        switch action {
        case .close:
            dismiss()
        case .create:
            if let created = store.addCustomProfile(copying: savedDraft, selectOnCreate: false) { loadDraft(created) }
        case .select(let id):
            if let profile = store.profiles.first(where: { $0.id == id }) { loadDraft(profile) }
        case .delete:
            store.delete(draft)
            if let selected = store.selectedProfile { loadDraft(selected) }
        case .convertToTwoPoint:
            convertToTwoPointCurve()
            curveMode = 0
        }
    }

    private var confirmationTitle: String {
        switch pendingAction {
        case .delete: "Eliminar perfil".localized
        case .convertToTwoPoint: "Simplificar curva".localized
        default: "Descartar cambios sin guardar".localized
        }
    }

    private var confirmationMessage: String {
        switch pendingAction {
        case .delete: "Se eliminará el perfil «%@». Esta acción no se puede deshacer.".localized(draft.name)
        case .convertToTwoPoint: "La curva de 2 puntos reemplazará los puntos y las reglas actuales. Puedes cerrar sin guardar para recuperar el perfil guardado.".localized
        default: "Los cambios de «%@» se perderán. Guarda el perfil antes de continuar si quieres conservarlos.".localized(draft.name)
        }
    }

    private var confirmationAction: String {
        switch pendingAction {
        case .delete: "Eliminar perfil".localized
        case .convertToTwoPoint: "Simplificar curva".localized
        default: "Descartar cambios".localized
        }
    }

    private static func usesTwoPointEditor(_ profile: FanControlProfile) -> Bool {
        guard profile.minimumFraction == 0, profile.maximumFraction == 1,
              profile.rules.count == 1, profile.rules[0].curve.count == 2 else { return false }
        let points = profile.rules[0].curve
        return points[0].fanFraction == 0 && points[1].fanFraction == 1 &&
            ProfileEditingPolicy.minimumTemperatureRange.contains(points[0].temperature) &&
            ProfileEditingPolicy.maximumTemperatureRange.contains(points[1].temperature) &&
            points[1].temperature >= points[0].temperature + 5
    }

    private func convertToTwoPointCurve() {
        ensureFirstRule()
        var rule = draft.rules[0]
        let points = rule.curve.sorted { $0.temperature < $1.temperature }
        let range = ProfileEditingPolicy.twoPointTemperatures(minimum: points.first?.temperature ?? 45, maximum: points.last?.temperature ?? 80)
        rule.curve = [.init(temperature: range.minimum, fanFraction: 0), .init(temperature: range.maximum, fanFraction: 1)]
        draft.rules = [rule]
        draft.minimumFraction = 0
        draft.maximumFraction = 1
    }

    private func ensureFirstRule() {
        if draft.rules.isEmpty { draft.rules = [Self.twoPointRule()] }
    }

    private func finiteBinding(_ binding: Binding<Double>, range: ClosedRange<Double>, fallback: Double) -> Binding<Double> {
        Binding(
            get: { ProfileEditingPolicy.clamped(binding.wrappedValue, to: range, fallback: fallback) },
            set: { binding.wrappedValue = ProfileEditingPolicy.clamped($0, to: range, fallback: fallback) }
        )
    }

    private func sourceBinding(for rule: Binding<SensorFanRule>) -> Binding<SensorRuleSource> {
        Binding(
            get: { rule.wrappedValue.source },
            set: { source in
                var value = rule.wrappedValue
                value.source = source
                switch source {
                case .category:
                    if SensorCategory(rawValue: value.sourceID ?? "") == nil { value.sourceID = SensorCategory.cpu.rawValue }
                case .sensor:
                    if !monitor.freshSensors.contains(where: { $0.id == value.sourceID }) { value.sourceID = nil }
                case .hottest, .composite:
                    value.sourceID = nil
                }
                rule.wrappedValue = value
            }
        )
    }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Perfiles".localized)
                    .font(.headline)
                    .padding(.horizontal)

                List(visibleProfiles, selection: Binding(
                    get: { draft.id },
                    set: { id in
                        guard id != draft.id else { return }
                        request(.select(id))
                    }
                )) { profile in
                    Label(profile.name.localized, systemImage: profile.isBuiltIn ? "shield" : "slider.horizontal.3")
                        .symbolRenderingMode(.hierarchical)
                        .tag(profile.id)
                }

                HStack(spacing: 8) {
                    Button {
                        request(.create)
                    } label: {
                        Image(systemName: "plus")
                            .symbolRenderingMode(.hierarchical)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!store.canCreateProfile)
                    .accessibilityLabel("Añadir nuevo perfil personalizado".localized)
                    .help(store.canCreateProfile ? "Añadir nuevo perfil personalizado".localized : "Límite de perfiles alcanzado".localized)

                    Button(role: .destructive) {
                        pendingAction = .delete
                    } label: {
                        Image(systemName: "minus")
                            .symbolRenderingMode(.hierarchical)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .disabled(draft.isBuiltIn)
                    .accessibilityLabel("Eliminar el perfil seleccionado".localized)
                    .help("Eliminar el perfil seleccionado".localized)
                    Spacer()
                }
                .padding([.horizontal, .bottom])
            }
            .frame(minWidth: 210, idealWidth: 230)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    TextField("Nombre".localized, text: $draft.name)
                        .font(.title2.weight(.semibold))
                        .accessibilityLabel("Nombre del perfil".localized)

                    Picker("Tipo de perfil".localized, selection: Binding(
                        get: { draft.fixedSpeedRPM != nil ? 1 : 0 },
                        set: { type in
                            if type == 1 {
                                guard let rpmRange else { return }
                                draft.fixedSpeedRPM = ((rpmRange.lowerBound + rpmRange.upperBound) / 2).safeInt
                            } else {
                                draft.fixedSpeedRPM = nil
                            }
                        }
                    )) {
                        Text("Curva de temperatura / Reglas".localized).tag(0)
                        Text("Velocidad fija (Manual)".localized).tag(1)
                            .disabled(rpmRange == nil && draft.fixedSpeedRPM == nil)
                    }
                    .pickerStyle(.segmented)
                    .tint(theme.accentFill)

                    if let fixedSpeed = draft.fixedSpeedRPM {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                LabeledContent("Velocidad".localized) {
                                    Text("\(fixedSpeed) RPM")
                                        .monospacedDigit()
                                        .fontWeight(.semibold)
                                }
                                if let rpmRange, rpmRange.lowerBound < rpmRange.upperBound {
                                    Slider(
                                        value: Binding(
                                            get: { ProfileEditingPolicy.clamped(Double(fixedSpeed), to: rpmRange, fallback: rpmRange.lowerBound) },
                                            set: { draft.fixedSpeedRPM = ProfileEditingPolicy.clamped($0, to: rpmRange, fallback: rpmRange.lowerBound).safeInt }
                                        ),
                                        in: rpmRange,
                                        step: 1
                                    )
                                    .accessibilityLabel("Velocidad fija en RPM".localized)
                                    .accessibilityValue("\(fixedSpeed) RPM")
                                    .accessibilityHint("Ajusta las RPM continuas de este perfil".localized)
                                    .help("Define la velocidad fija para este perfil".localized)
                                }
                            }
                            if rpmRange == nil {
                                Label("No hay un rango de RPM común y validado para todos los ventiladores.".localized, systemImage: "info.circle")
                                    .font(.caption)
                                    .foregroundStyle(AppPalette.warningText)
                            } else if ProfileEditingPolicy.fixedRPM(Double(fixedSpeed), range: rpmRange) == nil {
                                Text("La velocidad guardada está fuera del rango común de este equipo.".localized)
                                    .font(.caption)
                                    .foregroundStyle(AppPalette.warningText)
                            }
                            Text("El ventilador funcionará continuamente a esta velocidad constante, a menos que la temperatura suba a niveles de advertencia de seguridad.".localized)
                                .font(.caption)
                                .foregroundStyle(AppPalette.secondaryText)
                        }
                        .padding(.vertical, 8)
                    } else {
                        Picker("Modo de curva".localized, selection: Binding(
                            get: { curveMode },
                            set: { value in
                                if value == 0 && !draft.isBuiltIn && !Self.usesTwoPointEditor(draft) {
                                    pendingAction = .convertToTwoPoint
                                } else { curveMode = value }
                            }
                        )) {
                            Text("Curva Inteligente de 2 Puntos".localized).tag(0)
                            Text("Reglas avanzadas multipunto".localized).tag(1)
                        }
                        .pickerStyle(.segmented)
                        .tint(theme.accentFill)
                        .padding(.vertical, 4)

                        if curveMode == 0 {
                            twoPointEditor
                                .onAppear { if !draft.isBuiltIn { ensureFirstRule() } }
                        } else {
                            HStack {
                                LabeledContent("Piso".localized) {
                                    Text(draft.minimumFraction, format: .percent.precision(.fractionLength(0)))
                                        .monospacedDigit()
                                }
                                Slider(value: Binding(
                                    get: { ProfileEditingPolicy.clamped(draft.minimumFraction, to: 0...1, fallback: 0) },
                                    set: {
                                        draft.minimumFraction = ProfileEditingPolicy.clamped($0, to: 0...1, fallback: 0)
                                        draft.maximumFraction = max(draft.minimumFraction, ProfileEditingPolicy.clamped(draft.maximumFraction, to: 0...1, fallback: 1))
                                    }
                                ), in: 0...1, step: 0.05)
                                    .accessibilityLabel("Piso de velocidad mínima".localized)
                                    .accessibilityValue(draft.minimumFraction.formatted(.percent.precision(.fractionLength(0))))
                                    .accessibilityHint("Ajusta el porcentaje de velocidad mínima para este perfil".localized)
                                    .help("Velocidad mínima garantizada".localized)
                            }

                            HStack {
                                LabeledContent("Techo".localized) {
                                    Text(draft.maximumFraction, format: .percent.precision(.fractionLength(0)))
                                        .monospacedDigit()
                                }
                                Slider(value: Binding(
                                    get: { ProfileEditingPolicy.clamped(draft.maximumFraction, to: 0...1, fallback: 1) },
                                    set: {
                                        draft.maximumFraction = ProfileEditingPolicy.clamped($0, to: 0...1, fallback: 1)
                                        draft.minimumFraction = min(draft.maximumFraction, ProfileEditingPolicy.clamped(draft.minimumFraction, to: 0...1, fallback: 0))
                                    }
                                ), in: 0...1, step: 0.05)
                                    .accessibilityLabel("Techo de velocidad máxima".localized)
                                    .accessibilityValue(draft.maximumFraction.formatted(.percent.precision(.fractionLength(0))))
                                    .accessibilityHint("Ajusta el porcentaje de velocidad máxima permitida para este perfil".localized)
                                    .help("Velocidad máxima permitida".localized)
                            }

                            Divider()

                            HStack {
                                Text("Reglas por sensor".localized)
                                    .font(.headline)
                                Spacer()
                                Button("Añadir regla".localized, systemImage: "plus") {
                                    draft.rules.append(Self.newRule())
                                }
                                .disabled(draft.rules.count >= ProfileEditingPolicy.maximumRuleCount)
                                .help("Añade una regla térmica adicional".localized)
                            }

                            ForEach($draft.rules) { $rule in
                                ruleEditor(rule: $rule)
                            }
                        }
                    }
                }
                .padding(24)
                .disabled(draft.isBuiltIn)
            }
            .frame(minWidth: 560)
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text((saveFeedback ?? (draft.isBuiltIn
                    ? "Los perfiles integrados son de solo lectura. Usa + para crear una copia editable."
                    : missingSensorIDs.isEmpty ? "La regla que solicite más refrigeración tiene prioridad."
                    : "Selecciona un sensor disponible para las reglas activas.")).localized)
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
                Spacer()
                Button("Cerrar".localized) { request(.close) }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                    .help("Cierra este editor (Esc)".localized)
                Button((draft.isBuiltIn ? "Activar" : "Guardar y activar").localized) {
                    guard canSave else { return }
                    HapticFeedback.performAlignment()
                    if !draft.isBuiltIn { store.update(draft) }
                    guard let saved = store.profiles.first(where: { $0.id == draft.id }) else { return }
                    loadDraft(saved)
                    if monitor.activateProfile(saved) {
                        saveFeedback = "Solicitud de activación enviada."
                    } else {
                        saveFeedback = saved.isBuiltIn
                            ? "No se inició la activación. Revisa el acceso y los ventiladores."
                            : "Perfil guardado. No se inició la activación; revisa el acceso y los ventiladores."
                    }
                }
                .disabled(!canSave)
                .buttonStyle(.borderedProminent)
                .tint(theme.accentFill)
                .foregroundStyle(.white)
                .keyboardShortcut(.defaultAction)
                .help((draft.isBuiltIn ? "Solicita activar este perfil (Intro)" : "Guarda el perfil y solicita su activación (Intro)").localized)
            }
            .padding()
            .background(.bar)
        }
        .frame(width: 880, height: 680)
        .background(AppPalette.surface)
        .tint(theme.accent)
        .interactiveDismissDisabled(hasUnsavedChanges)
        .alert(confirmationTitle, isPresented: Binding(
            get: { pendingAction != nil },
            set: { if !$0 { pendingAction = nil } }
        )) {
            Button("Continuar editando".localized, role: .cancel) { pendingAction = nil }
            if let action = pendingAction {
                Button(confirmationAction, role: .destructive) {
                    pendingAction = nil
                    perform(action)
                }
            }
        } message: {
            Text(confirmationMessage)
        }
    }

    private func ruleEditor(rule: Binding<SensorFanRule>) -> some View {
        let boundRule = rule.wrappedValue
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle("Habilitar regla".localized, isOn: rule.isEnabled)
                    .labelsHidden()
                    .accessibilityLabel("Habilitar regla".localized)
                TextField("Nombre de la regla".localized, text: rule.name)
                    .font(.headline)
                    .accessibilityLabel("Nombre de la regla".localized)
                Spacer()
                Button(role: .destructive) {
                    draft.rules.removeAll { $0.id == boundRule.id }
                } label: {
                    Image(systemName: "trash")
                        .symbolRenderingMode(.hierarchical)
                }
                .help("Eliminar esta regla".localized)
                .accessibilityLabel("Eliminar esta regla".localized)
            }

            Picker("Fuente".localized, selection: sourceBinding(for: rule)) {
                ForEach(SensorRuleSource.allCases, id: \.self) { source in
                    Text(source == .sensor ? source.displayName.localized
                         : "\(source.displayName.localized) · \("Calculado".localized)")
                        .tag(source)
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
                Picker("Sensor".localized, selection: Binding(
                    get: { rule.wrappedValue.sourceID ?? "" },
                    set: { rule.wrappedValue.sourceID = $0 }
                )) {
                    let selectedID = rule.wrappedValue.sourceID ?? ""
                    if !monitor.freshSensors.contains(where: { $0.id == selectedID }) {
                        Text(selectedID.isEmpty ? "Elige un sensor...".localized : "Sensor no disponible: %@".localized(selectedID)).tag(selectedID)
                    }
                    ForEach(monitor.freshSensors) { sensor in
                        Text("\(sensor.name) · \(sensor.origin.displayName.localized) (\(sensor.formattedTemperature))")
                            .tag(sensor.id)
                            .help(sensor.id)
                    }
                }
            }

            Text("Curva temperatura → ventilador".localized)
                .font(.subheadline.weight(.semibold))

            ForEach(rule.curve) { $point in
                HStack(spacing: 12) {
                    Text("\(point.temperature.safeInt) °C")
                        .monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                    Slider(value: finiteBinding($point.temperature, range: ProfileEditingPolicy.curveTemperatureRange, fallback: 50), in: ProfileEditingPolicy.curveTemperatureRange, step: 1)
                        .accessibilityLabel("Temperatura de activación".localized)
                        .accessibilityValue("\(point.temperature.safeInt) °C")
                        .accessibilityHint("Temperatura a la que aplica este nivel de ventilador".localized)
                        .help("Temperatura umbral en °C".localized)
                    Text(point.fanFraction, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 45, alignment: .trailing)
                    Slider(value: finiteBinding($point.fanFraction, range: 0...1, fallback: 0), in: 0...1, step: 0.05)
                        .accessibilityLabel("Velocidad de ventilador".localized)
                        .accessibilityValue(point.fanFraction.formatted(.percent.precision(.fractionLength(0))))
                        .accessibilityHint("Porcentaje de velocidad asignado a esta temperatura".localized)
                        .help("Porcentaje de velocidad del ventilador".localized)
                    Button {
                        let pointID = point.id
                        rule.wrappedValue.curve.removeAll { $0.id == pointID }
                    } label: {
                        Image(systemName: "xmark.circle")
                            .symbolRenderingMode(.hierarchical)
                    }
                    .buttonStyle(.plain)
                    .disabled(rule.wrappedValue.curve.count <= 1)
                    .help("Eliminar este punto de la curva térmica".localized)
                    .accessibilityLabel("Eliminar punto de %d °C".localized(point.temperature.safeInt))
                }
            }

            Button("Añadir punto".localized, systemImage: "plus") {
                let last = rule.wrappedValue.curve.max(by: { $0.temperature < $1.temperature })
                rule.wrappedValue.curve.append(
                    ThermalCurvePoint(
                        temperature: min((last?.temperature ?? 50) + 5, 105),
                        fanFraction: min((last?.fanFraction ?? 0.4) + 0.1, 1)
                    )
                )
            }
            .disabled(rule.wrappedValue.curve.count >= ProfileEditingPolicy.maximumPointCount)
        }
        .padding(16)
        .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 14))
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

    private static func twoPointRule() -> SensorFanRule {
        SensorFanRule(
            name: "Curva lineal 2 puntos",
            source: .hottest,
            sourceID: nil,
            curve: [
                .init(temperature: 45, fanFraction: 0.0),
                .init(temperature: 80, fanFraction: 1.0)
            ]
        )
    }

    private var twoPointEditor: some View {
        let ruleBinding = Binding<SensorFanRule>(
            get: {
                draft.rules.first ?? Self.twoPointRule()
            },
            set: { ensureFirstRule(); draft.rules[0] = $0 }
        )

        let tMinBinding = Binding<Double>(
            get: {
                let points = draft.rules.first?.curve ?? []
                return ProfileEditingPolicy.twoPointTemperatures(
                    minimum: points.first?.temperature ?? 45,
                    maximum: points.dropFirst().first?.temperature ?? 80
                ).minimum
            },
            set: { value in
                ensureFirstRule()
                let range = ProfileEditingPolicy.twoPointTemperatures(
                    minimum: value,
                    maximum: draft.rules[0].curve.dropFirst().first?.temperature ?? 80
                )
                draft.rules[0].curve = [
                    .init(temperature: range.minimum, fanFraction: 0),
                    .init(temperature: range.maximum, fanFraction: 1)
                ]
            }
        )
        let tMaxBinding = Binding<Double>(
            get: {
                let points = draft.rules.first?.curve ?? []
                return ProfileEditingPolicy.twoPointTemperatures(
                    minimum: points.first?.temperature ?? 45,
                    maximum: points.dropFirst().first?.temperature ?? 80
                ).maximum
            },
            set: { value in
                ensureFirstRule()
                let upper = ProfileEditingPolicy.clamped(value, to: ProfileEditingPolicy.maximumTemperatureRange, fallback: 80)
                let range = ProfileEditingPolicy.twoPointTemperatures(
                    minimum: min(draft.rules[0].curve.first?.temperature ?? 45, upper - 5),
                    maximum: upper
                )
                draft.rules[0].curve = [
                    .init(temperature: range.minimum, fanFraction: 0),
                    .init(temperature: range.maximum, fanFraction: 1)
                ]
            }
        )

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Sensor objetivo".localized)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button {
                        let suggested = monitor.suggestIntelligentTwoPointRange(
                            sensorID: draft.rules.first?.source == .sensor ? draft.rules.first?.sourceID : nil
                        )
                        tMinBinding.wrappedValue = suggested.minTemp
                        tMaxBinding.wrappedValue = suggested.maxTemp
                        HapticFeedback.performAlignment()
                    } label: {
                        Label("Sugerir rango térmico".localized, systemImage: "sparkles")
                            .font(.caption2.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Sugiere un rango inicial según la temperatura actual y la fuente de energía; puedes ajustarlo".localized)
                }

                Picker("Fuente".localized, selection: sourceBinding(for: ruleBinding)) {
                    Text("\("El sensor más caliente (Recomendado)".localized) · \("Calculado".localized)").tag(SensorRuleSource.hottest)
                    Text("\("Temperatura compuesta".localized) · \("Calculado".localized)").tag(SensorRuleSource.composite)
                    Text("\("Categoría".localized) · \("Calculado".localized)").tag(SensorRuleSource.category)
                    Text("Sensor específico".localized).tag(SensorRuleSource.sensor)
                }
                .labelsHidden()

                if draft.rules.first?.source == .category {
                    Picker("Categoría".localized, selection: Binding(
                        get: { draft.rules.first?.sourceID ?? SensorCategory.cpu.rawValue },
                        set: { ensureFirstRule(); draft.rules[0].sourceID = $0 }
                    )) {
                        ForEach(SensorCategory.allCases, id: \.self) { category in
                            Text(category.displayName.localized).tag(category.rawValue)
                        }
                    }
                } else if draft.rules.first?.source == .sensor {
                    Picker("Sensor".localized, selection: Binding(
                        get: { draft.rules.first?.sourceID ?? "" },
                        set: { ensureFirstRule(); draft.rules[0].sourceID = $0 }
                    )) {
                        let selectedID = draft.rules.first?.sourceID ?? ""
                        if !monitor.freshSensors.contains(where: { $0.id == selectedID }) {
                            Text(selectedID.isEmpty ? "Elige un sensor...".localized : "Sensor no disponible: %@".localized(selectedID)).tag(selectedID)
                        }
                        ForEach(monitor.freshSensors) { sensor in
                            Text("\(sensor.name) · \(sensor.origin.displayName.localized) (\(sensor.formattedTemperature))")
                                .tag(sensor.id)
                                .help(sensor.id)
                        }
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Temperatura de inicio (Aceleración de ventiladores):".localized)
                            .font(.subheadline)
                        Spacer()
                        Text("\(tMinBinding.wrappedValue.safeInt) °C")
                            .monospacedDigit()
                            .font(.headline)
                            .foregroundStyle(.primary)
                    }
                    Slider(value: tMinBinding, in: ProfileEditingPolicy.minimumTemperatureRange, step: 1)
                        .tint(theme.accent)
                        .accessibilityLabel("Temperatura de inicio (Aceleración de ventiladores):".localized)
                        .accessibilityValue("\(tMinBinding.wrappedValue.safeInt) °C")
                    Text("Por debajo de esta temperatura el ventilador se mantiene al mínimo o apagado.".localized)
                        .font(.caption2)
                        .foregroundStyle(AppPalette.secondaryText)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Temperatura máxima (100% velocidad RPM):".localized)
                            .font(.subheadline)
                        Spacer()
                        Text("\(tMaxBinding.wrappedValue.safeInt) °C")
                            .monospacedDigit()
                            .font(.headline)
                            .foregroundStyle(.primary)
                    }
                    Slider(value: tMaxBinding, in: ProfileEditingPolicy.maximumTemperatureRange, step: 1)
                        .tint(theme.accent)
                        .accessibilityLabel("Temperatura máxima (100% velocidad RPM):".localized)
                        .accessibilityValue("\(tMaxBinding.wrappedValue.safeInt) °C")
                    Text("A partir de esta temperatura el ventilador operará al 100% para máxima protección térmica.".localized)
                        .font(.caption2)
                        .foregroundStyle(AppPalette.secondaryText)
                }

                Picker("Interpolación acústica".localized, selection: Binding(
                    get: { draft.rules.first?.interpolationMode ?? .intelligentSpline },
                    set: { ensureFirstRule(); draft.rules[0].interpolationMode = $0 }
                )) {
                    Text("Curva S suavizada (transición gradual)".localized).tag(CurveInterpolationMode.intelligentSpline)
                    Text("Lineal (Estándar)".localized).tag(CurveInterpolationMode.linear)
                }
                .pickerStyle(.menu)
            }

            Text("Curva inteligente de 2 puntos activa: aceleración adaptativa entre %d °C y %d °C.".localized(tMinBinding.wrappedValue.safeInt, tMaxBinding.wrappedValue.safeInt))
                .font(.caption)
                .foregroundStyle(AppPalette.secondaryText)
                .padding(.top, 4)
        }
        .padding(16)
        .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct ThermalAlertsSettings: View {
    @ObservedObject var service: ThermalAlertService
    @ObservedObject private var langManager = LanguageManager.shared

    var body: some View {
        Toggle("Alertas térmicas".localized, isOn: $service.isEnabled)
            .help("Envía notificaciones del sistema cuando la temperatura supera el umbral".localized)
        if service.isEnabled {
            LabeledContent("Avisar desde %d °C".localized(service.threshold.safeInt)) {
                Slider(value: $service.threshold, in: 65...100, step: 1)
                    .frame(width: 230)
                    .accessibilityLabel("Umbral de temperatura para alertas".localized)
                    .accessibilityValue("\(service.threshold.safeInt) °C")
                    .accessibilityHint("Ajusta la temperatura a partir de la cual se notifica".localized)
                    .help("Ajusta la temperatura a partir de la cual recibirás una notificación de alerta".localized)
            }
            if service.authorizationStatus != .authorized {
                Button("Permitir notificaciones".localized) { service.requestAuthorization() }
                    .help("Solicita permiso a macOS para enviar notificaciones de alerta térmica".localized)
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
    @Environment(\.appTheme) private var theme
    @ObservedObject var service: SignedUpdateService
    @ObservedObject private var langManager = LanguageManager.shared

    var body: some View {
        LabeledContent("Repositorio y Releases".localized) {
            Link(destination: URL(string: "https://github.com/DIEGOV956/VentiladorMacOS")!) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.forward.app")
                        .symbolRenderingMode(.hierarchical)
                    Text("github.com/DIEGOV956/VentiladorMacOS")
                }
            }
            .tint(theme.accent)
        }
        HStack {
            Link(destination: URL(string: "https://github.com/DIEGOV956/VentiladorMacOS/releases")!) {
                Label("Ver versiones en GitHub".localized, systemImage: "arrow.down.circle.fill")
                    .symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accentFill)
            .foregroundStyle(.white)
            .help("Abre el navegador web para ver los releases oficiales del proyecto".localized)
        }
        Text("Descarga las nuevas versiones, consulta el código fuente y las notas de actualización oficiales en GitHub.".localized)
            .font(.caption)
            .foregroundStyle(AppPalette.secondaryText)
    }
}
