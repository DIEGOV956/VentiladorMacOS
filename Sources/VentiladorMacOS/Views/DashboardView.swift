// DashboardView.swift
// The original Mac Control Deck identity, rebuilt with macOS 27 Liquid Glass.

import SwiftUI
import Charts

private enum DeckTab: String, CaseIterable, Identifiable {
    case sensors = "Sensores"
    case history = "Historial"
    case physical = "Mapa físico"

    var id: Self { self }

    var icon: String {
        switch self {
        case .sensors: "thermometer.medium"
        case .history: "chart.xyaxis.line"
        case .physical: "cpu"
        }
    }
}

private enum DeckPreset: String, CaseIterable, Identifiable {
    case automatic = "Auto"
    case smart = "Inteligente"
    case gamer = "Gamer"
    case silent = "Silencioso"
    case performance = "Rendimiento"
    case maximum = "Máximo"

    var id: Self { self }

    var icon: String {
        switch self {
        case .automatic: "arrow.triangle.2.circlepath"
        case .smart: "sparkles"
        case .gamer: "gamecontroller.fill"
        case .silent: "speaker.slash"
        case .performance: "flame"
        case .maximum: "wind"
        }
    }

    var color: Color {
        switch self {
        case .automatic: .blue
        case .smart: .cyan
        case .gamer: .purple
        case .silent: .green
        case .performance: .orange
        case .maximum: .red
        }
    }
}

private enum HistoryWindow: Int, CaseIterable, Identifiable {
    case oneHour = 1
    case sixHours = 6
    case oneDay = 24
    case sevenDays = 168

    var id: Int { rawValue }
    var interval: TimeInterval { TimeInterval(rawValue) * 60 * 60 }

    var label: String {
        switch self {
        case .oneHour: "1 h"
        case .sixHours: "6 h"
        case .oneDay: "24 h"
        case .sevenDays: "7 d"
        }
    }
}

struct DashboardView: View {
    @EnvironmentObject private var monitor: FanMonitorService
    @Environment(\.openSettings) private var openSettings
    @Environment(\.controlActiveState) private var controlActiveState
    @ObservedObject private var langManager = LanguageManager.shared

    @State private var selectedTab: DeckTab = .physical
    @State private var selectedSensorCategory: SensorCategory?
    @State private var showUserAgreement = false
    @State private var showCreateProfileSheet = false
    @State private var showLearningInsights = false
    @State private var historyWindow: HistoryWindow = .oneDay

    var body: some View {
        ZStack {
            DeckAmbientBackground()

            HSplitView {
                controlDeck
                    .frame(minWidth: 340, idealWidth: 380, maxWidth: 440)

                mainDeck
                    .frame(minWidth: 650, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea()
        .alert("No se pudo cambiar la velocidad".localized, isPresented: controlAlertBinding) {
            if !monitor.helperAvailable {
                Button("Autorizar control".localized) { monitor.installPrivilegedHelper() }
            }
            Button("Aceptar".localized, role: .cancel) { monitor.controlErrorMessage = nil }
        } message: {
            Text((monitor.controlErrorMessage ?? "El cambio no pudo completarse.").localized)
        }
        .sheet(isPresented: $showUserAgreement) {
            UserAgreementView(
                isAlreadyAccepted: monitor.hasAcceptedCurrentAgreement,
                onAccept: { monitor.acceptCurrentAgreement() }
            )
        }
        .sheet(isPresented: $showCreateProfileSheet) {
            QuickCreateProfileSheet(monitor: monitor)
        }
        .sheet(isPresented: $showLearningInsights) {
            VStack(spacing: 0) {
                HStack {
                    Label("Motor inteligente local".localized, systemImage: "brain.head.profile")
                        .font(.headline)
                    Spacer()
                    Button("Cerrar".localized) { showLearningInsights = false }
                }
                .padding()
                Divider()
                LearningInsightsView(engine: monitor.learningEngine)
            }
            .frame(width: 700, height: 700)
        }
        .onAppear {
            synchronizeDashboardActivity()
            if !monitor.hasAcceptedCurrentAgreement {
                showUserAgreement = true
            }
        }
        .onChange(of: controlActiveState) { _, _ in
            synchronizeDashboardActivity()
        }
        .onDisappear { monitor.isDashboardVisible = false }
        .background {
            Group {
                Button("") { selectedTab = .sensors }.keyboardShortcut("1", modifiers: .command)
                Button("") { selectedTab = .history }.keyboardShortcut("2", modifiers: .command)
                Button("") { selectedTab = .physical }.keyboardShortcut("3", modifiers: .command)
                Button("") { showCreateProfileSheet = true }.keyboardShortcut("n", modifiers: .command)
            }
            .opacity(0)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Control deck

    private var controlDeck: some View {
        VStack(spacing: 0) {
            brandHeader
                .padding(.horizontal, 16)
                .padding(.top, 24)
                .padding(.bottom, 8)

            ScrollView {
                VStack(spacing: 8) {
                    thermalHeadroomCard
                    ThermalContributorCard(monitor: monitor.processMonitor)

                    if !monitor.canControlFans || monitor.isWriteRestricted {
                        controlAccessCard
                    }

                    if monitor.fans.isEmpty {
                        fanlessCard
                    } else {
                        GlassEffectContainer(spacing: 8) {
                            VStack(spacing: 8) {
                                ForEach(Array(monitor.fans.enumerated()), id: \.element.id) { index, fan in
                                    FanCardView(
                                        fan: fan,
                                        canControl: monitor.canControlFans,
                                        isApplying: monitor.pendingFanControls.contains(fan.id),
                                        profileStore: monitor.profileStore,
                                        onModeChanged: { monitor.setFanMode(fan.id, mode: $0) },
                                        onTargetRPMChanged: { monitor.setFanTargetRPM(fan.id, rpm: $0) },
                                        onProfileActivated: { monitor.activateProfile($0) }
                                    )

                                    if index == 0 && monitor.fans.count > 1 && monitor.fans.contains(where: { $0.mode == .smart || $0.mode == .gamer }) {
                                        smartProfilesSection
                                            .transition(.opacity.combined(with: .move(edge: .top)))
                                    }
                                }

                                if monitor.fans.count == 1 && monitor.fans.contains(where: { $0.mode == .smart || $0.mode == .gamer }) {
                                    smartProfilesSection
                                        .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
            .scrollEdgeEffectStyle(.hard, for: .top)
        }
        .background(.ultraThinMaterial)
        .overlay(alignment: .trailing) {
            Divider()
        }
    }

    private func synchronizeDashboardActivity() {
        // A suppressed SwiftUI Window can instantiate its content and call
        // onAppear without ever becoming visible. Treat only the key window as
        // foreground work so hidden/minimized dashboards cannot keep display-
        // link animations and foreground SMC polling alive.
        monitor.isDashboardVisible = controlActiveState == .key
    }

    private var brandHeader: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(.cyan.opacity(0.14))
                Image(systemName: "fan.fill")
                    .font(.system(size: 14, weight: .bold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.cyan)
            }
            .frame(width: 28, height: 28)
            .glassEffect(.regular, in: Circle())

            VStack(alignment: .leading, spacing: 0) {
                Text("VENTILADOR".localized)
                    .font(.system(size: 13, weight: .heavy, design: .default))
                Text("Mac Control Deck".localized)
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Circle()
                .fill(monitor.isConnected ? Color.green : Color.red)
                .frame(width: 7, height: 7)
                .shadow(color: monitor.isConnected ? .green.opacity(0.8) : .red.opacity(0.8), radius: 3)
                .help(monitor.isConnected ? "SMC conectado".localized : "SMC no disponible".localized)
        }
        .frame(height: 32)
    }

    private var smartProfilesSection: some View {
        let activeProfile = monitor.profileStore.selectedProfile
        let activeColor: Color = {
            switch activeProfile?.name {
            case "Gamer": return .purple
            case "Rendimiento": return .orange
            case "Equilibrado": return .cyan
            case "Silencioso": return .green
            default: return .cyan
            }
        }()

        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(activeColor)
                    Text("Perfil inteligente".localized)
                        .font(.subheadline.weight(.semibold))
                }
                Spacer()
                if let activeProfile {
                    Text(activeProfile.name.localized)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(activeColor)
                }
            }

            HStack(spacing: 5) {
                ForEach(monitor.profileStore.adaptiveProfiles) { profile in
                    let isSelected = monitor.profileStore.selectedProfileID == profile.id
                    let profileColor: Color = {
                        switch profile.name {
                        case "Gamer": return .purple
                        case "Rendimiento": return .orange
                        case "Equilibrado": return .cyan
                        case "Silencioso": return .green
                        default: return .blue
                        }
                    }()
                    let profileIcon: String = {
                        switch profile.name {
                        case "Gamer": return "gamecontroller.fill"
                        case "Rendimiento": return "flame.fill"
                        case "Equilibrado": return "sparkles"
                        case "Silencioso": return "speaker.slash.fill"
                        default: return "slider.horizontal.3"
                        }
                    }()

                    Button {
                        monitor.profileStore.selectedProfileID = profile.id
                        monitor.activateProfile(profile)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: profileIcon)
                                .font(.system(size: 10, weight: .semibold))
                            Text(profile.name.localized)
                                .font(.system(size: 9.5, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .foregroundStyle(isSelected ? profileColor : .secondary)
                    }
                    .buttonStyle(.glass(.regular.tint(isSelected ? profileColor.opacity(0.22) : nil)))
                    .help(profile.name.localized)
                }
            }

            learningProgressStrip
        }
        .padding(10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private var learningProgressStrip: some View {
        let engine = monitor.learningEngine
        let activity = engine.learningActivity
        let prediction = engine.activePrediction
        let predictionIsApplied = prediction?.shouldActNow == true &&
            monitor.fans.contains(where: { $0.mode == .smart || $0.mode == .gamer })
        let maturity = engine.modelConfidence

        let title: String = {
            if !engine.isEnabled { return "Aprendizaje pausado".localized }
            if activity.isObserving { return "Aprendiendo ahora".localized }
            if predictionIsApplied { return "Modelo aprendido actuando".localized }
            if engine.totalSessionsLearned > 0 { return "Aprendizaje local activo".localized }
            return "Listo para aprender".localized
        }()

        let detail: String = {
            if !engine.isEnabled {
                return "Actívalo desde las estadísticas del motor".localized
            }
            if activity.isObserving {
                let names = activity.appNames.prefix(2).joined(separator: " + ")
                let minutes = max(Int(ceil(activity.secondsUntilNextCheckpoint / 60)), 1)
                return "Observando %@ · próxima muestra en %d min".localized(names, minutes)
            }
            if predictionIsApplied, let prediction {
                return "%@ · piso preventivo %d RPM".localized(
                    prediction.appName,
                    Int(prediction.recommendedPreRampRPM)
                )
            }
            if engine.totalSessionsLearned > 0 {
                let recent = engine.mostRecentlyLearnedProfile?.displayName ?? "—"
                return "%d observaciones · %d apps · última: %@".localized(
                    engine.totalSessionsLearned,
                    engine.profiledAppCount,
                    recent
                )
            }
            return "Detectará una app demandante y mostrará el progreso aquí".localized
        }()

        return Button {
            showLearningInsights = true
        } label: {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: activity.isObserving ? "brain.fill" : "brain.head.profile")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(activity.isObserving ? .cyan : .purple)
                        .symbolEffect(.pulse, isActive: activity.isObserving)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(detail)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Text(activity.isObserving
                         ? "\(Int(activity.progressToNextCheckpoint * 100))%"
                         : "\(Int(maturity * 100))%")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(activity.isObserving ? .cyan : .purple)

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.tertiary)
                }

                ProgressView(
                    value: activity.isObserving ? activity.progressToNextCheckpoint : maturity
                )
                .tint(activity.isObserving ? .cyan : .purple)
            }
            .padding(8)
            .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help("Ver cómo aprende el motor inteligente".localized)
    }

    private var thermalHeadroomCard: some View {
        let fraction = ThermalHeadroom.fraction(for: monitor.compositeTemperature)
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("Reserva térmica".localized, systemImage: "gauge.with.dots.needle.50percent")
                    .font(.caption.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: fraction))
                    .foregroundStyle(headroomColor(fraction))
            }

            ProgressView(value: fraction)
                .tint(headroomColor(fraction))

            Text(headroomDescription(fraction).localized)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private var controlAccessCard: some View {
        HStack(spacing: 10) {
            Image(systemName: monitor.hasAcceptedCurrentAgreement ? "lock.shield.fill" : "doc.text.fill")
                .font(.title3)
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text((monitor.hasAcceptedCurrentAgreement ? "Control en modo lectura" : "Acuerdo pendiente").localized)
                    .font(.subheadline.weight(.semibold))
                Text((monitor.hasAcceptedCurrentAgreement ? "Autoriza para cambiar las RPM" : "Revisa las condiciones del control SMC").localized)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button((monitor.hasAcceptedCurrentAgreement ? "Autorizar" : "Revisar").localized) {
                if monitor.hasAcceptedCurrentAgreement {
                    monitor.installPrivilegedHelper()
                } else {
                    showUserAgreement = true
                }
            }
                .buttonStyle(.glassProminent)
                .tint(.orange)
                .controlSize(.small)
                .disabled(monitor.isInstallingHelper)
        }
        .padding(13)
        .glassEffect(
            .regular.tint(.orange.opacity(0.14)),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private var fanlessCard: some View {
        ContentUnavailableView(
            "Refrigeración pasiva".localized,
            systemImage: "wind.slash",
            description: Text("Este Mac no expone ventiladores controlables; el monitoreo térmico continúa activo.".localized)
        )
        .frame(maxWidth: .infinity, minHeight: 170)
        .background(
            .ultraThinMaterial,
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
        }
    }

    // MARK: - Main deck

    private var mainDeck: some View {
        VStack(spacing: 16) {
            mainDeckTopBar
            statusGrid
            contentPanel
        }
        .padding(.top, 34)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }

    private var mainDeckTopBar: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 700 {
                ZStack {
                    deckTabPicker
                        .frame(width: min(340, geometry.size.width * 0.42))

                    HStack {
                        Spacer()
                        mainDeckActions
                    }
                }
            } else {
                HStack(spacing: 12) {
                    deckTabPicker
                        .frame(maxWidth: min(340, geometry.size.width * 0.52))
                    Spacer(minLength: 12)
                    mainDeckActions
                }
            }
        }
        .frame(height: 32)
    }

    private var deckTabPicker: some View {
        Picker("Vista".localized, selection: $selectedTab) {
            ForEach(DeckTab.allCases) { tab in
                Label(tab.rawValue.localized, systemImage: tab.icon)
                    .tag(tab)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
    }

    private var mainDeckActions: some View {
        HStack(spacing: 8) {
                // SMC Status
                HStack(spacing: 5) {
                    Circle()
                        .fill(monitor.isConnected ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                        .shadow(color: (monitor.isConnected ? Color.green : Color.orange).opacity(0.6), radius: 3)
                    Text(monitor.isConnected ? "SMC conectado".localized : "Solo lectura".localized)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .glassEffect(.regular, in: Capsule())

                // Profile Selector Menu
                Menu {
                    Text("Perfil Térmico Activo".localized)
                    Divider()
                    Text("Inteligente".localized)
                    ForEach(monitor.profileStore.adaptiveProfiles) { profile in
                        Button {
                            monitor.activateProfile(profile)
                        } label: {
                            HStack {
                                Text(profile.name.localized)
                                if monitor.profileStore.selectedProfileID == profile.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    if !monitor.profileStore.fixedSpeedProfiles.isEmpty {
                        Divider()
                        Text("Manual".localized)
                        ForEach(monitor.profileStore.fixedSpeedProfiles) { profile in
                            Button {
                                monitor.activateProfile(profile)
                            } label: {
                                HStack {
                                    Text(profile.name.localized)
                                    if let fixedRPM = profile.fixedSpeedRPM {
                                        Text("(\(fixedRPM) RPM)")
                                    }
                                    if monitor.profileStore.selectedProfileID == profile.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        showCreateProfileSheet = true
                    } label: {
                        Label("Crear nuevo perfil con velocidad/nombre...".localized, systemImage: "plus.circle")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .semibold))
                        Text(monitor.profileStore.selectedProfile?.name.localized ?? "Perfil".localized)
                            .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .glassEffect(.regular, in: Capsule())
                }
                .buttonStyle(.plain)

                if !monitor.canControlFans {
                    Button {
                        if monitor.hasAcceptedCurrentAgreement {
                            monitor.installPrivilegedHelper()
                        } else {
                            showUserAgreement = true
                        }
                    } label: {
                        Label("Autorizar".localized, systemImage: "lock.shield")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }

                // Settings Button
                Button {
                    openSettings()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .glassEffect(.regular, in: Circle())
                }
                .buttonStyle(.plain)
                .help("Abrir ajustes".localized)
        }
    }

    private var statusGrid: some View {
        let categories = availableStatusCategories
        return LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(), spacing: 12),
                count: max(1, categories.count)
            ),
            spacing: 12
        ) {
            ForEach(categories, id: \.self) { category in
                ThermalSummaryGlassCard(
                    category: category,
                    value: monitor.representativeTemperature(for: category)
                )
            }
        }
    }

    private var contentPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label(panelStatusText, systemImage: panelStatusIcon)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)

            Divider()

            Group {
                switch selectedTab {
                case .sensors:
                    sensorsPanel
                case .history:
                    historyPanel
                case .physical:
                    MotherboardSchematicView()
                        .environmentObject(monitor)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var sensorsPanel: some View {
        VStack(spacing: 0) {
            compositeTemperatureStrip
                .padding(16)

            Divider()
                .padding(.horizontal, 16)

            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(filteredSensors) { sensor in
                        SensorTelemetryRow(sensor: sensor)
                    }
                }
                .padding(16)
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
        }
    }

    private var compositeTemperatureStrip: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.path.ecg")
                .font(.title3.weight(.semibold))
                .foregroundStyle(temperatureColor(monitor.compositeTemperature))

            VStack(alignment: .leading, spacing: 2) {
                Text("Temperatura compuesta".localized)
                    .font(.headline)
                Text("Índice térmico combinado de los sensores activos".localized)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Text("\("Categoría".localized):")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                Picker("", selection: $selectedSensorCategory) {
                    Text("Todos".localized).tag(nil as SensorCategory?)
                    ForEach(availableSensorCategories, id: \.self) { category in
                        Text(category.displayName).tag(category as SensorCategory?)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            Text(monitor.compositeTemperature, format: .number.precision(.fractionLength(1)))
                .font(.title2.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(temperatureColor(monitor.compositeTemperature))
                .contentTransition(.numericText(value: monitor.compositeTemperature))
            Text("°C")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var historyPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Historial térmico".localized)
                            .font(.headline)
                        Text("Temperatura, RPM y decisiones del motor inteligente".localized)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Intervalo".localized, selection: $historyWindow) {
                        ForEach(HistoryWindow.allCases) { window in
                            Text(window.label).tag(window)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 230)
                    Label("Pico %d°C".localized(maxTemperature.safeInt), systemImage: "flame.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(maxTemperature > 80 ? .red : .orange)
                }

                Chart {
                    ForEach(chartHistory) { point in
                        LineMark(
                            x: .value("Hora", point.timestamp),
                            y: .value("Temperatura", point.temperature)
                        )
                        .foregroundStyle(by: .value("Sensor", sensorName(for: point.sensorId)))
                        .interpolationMethod(.linear)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                    ForEach(chartLearningEvents.suffix(8)) { event in
                        RuleMark(x: .value("Evento inteligente", event.timestamp))
                            .foregroundStyle(eventColor(event).opacity(0.55))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let temperature = value.as(Double.self) {
                                Text("\(temperature.safeInt)°")
                            }
                        }
                    }
                }
                .frame(minHeight: 230)
                .accessibilityLabel("Gráfico del historial térmico".localized)
                .accessibilityValue(historyAccessibilitySummary)

                if !rpmHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Respuesta de ventiladores".localized)
                            .font(.subheadline.weight(.semibold))
                        Chart(rpmHistory) { point in
                            LineMark(
                                x: .value("Hora", point.timestamp),
                                y: .value("RPM", point.rpm)
                            )
                            .foregroundStyle(by: .value("Serie", rpmSeriesName(point.seriesID)))
                            .interpolationMethod(.linear)
                            .lineStyle(StrokeStyle(lineWidth: 1.8))
                        }
                        .chartYAxis {
                            AxisMarks(position: .leading)
                        }
                        .frame(height: 125)
                        .accessibilityLabel("Gráfico de RPM reales y objetivo".localized)
                    }
                }

                if !chartLearningEvents.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Actividad inteligente verificable".localized, systemImage: "brain.head.profile")
                            .font(.subheadline.weight(.semibold))
                        ForEach(chartLearningEvents.suffix(6).reversed()) { event in
                            HStack(alignment: .top, spacing: 9) {
                                Image(systemName: eventIcon(event))
                                    .foregroundStyle(eventColor(event))
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(event.title.localized)
                                            .font(.caption.weight(.semibold))
                                        Spacer()
                                        Text(event.timestamp, style: .time)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(event.localizedDetail)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                }

                Divider()

                ThermalForecastWidget(
                    forecast: monitor.forecast,
                    currentTemp: monitor.maxTemperature,
                    history: monitor.maximumTempHistory.map { ($0.timestamp, $0.temperature) }
                )
            }
            .padding(18)
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
    }

    // MARK: - Integrated Liquid Glass Header

    private var integratedHeader: some View {
        HStack(spacing: 12) {
            // Space for macOS traffic light window buttons (red / yellow / green)
            Spacer()
                .frame(width: 68)

            // Brand & Hardware Badge
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(.cyan.opacity(0.18))
                    Image(systemName: "fan.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.cyan)
                }
                .frame(width: 24, height: 24)

                Text("Ventilador macOS")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.primary)

                HStack(spacing: 3) {
                    Image(systemName: "cpu")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.purple)
                    Text(" \(monitor.compatibility.chipGeneration.rawValue)")
                        .font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                )
            }

            Spacer()

            // Center Status & Thermal Pill
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(monitor.isConnected ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                        .shadow(color: (monitor.isConnected ? Color.green : Color.orange).opacity(0.6), radius: 3)
                    Text(monitor.isConnected ? "SMC conectado".localized : "Solo lectura".localized)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                Text("•")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                HStack(spacing: 4) {
                    Image(systemName: "thermometer.medium")
                        .font(.caption2)
                        .foregroundStyle(tempColor(maxTemperature))
                    Text(String(format: "%.1f °C", maxTemperature))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                }

                Text("•")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.caption2)
                        .foregroundStyle(.purple)
                    Text(monitor.profileStore.selectedProfile?.name.localized ?? "Adaptativo".localized)
                        .font(.caption2.weight(.semibold))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(LinearGradient(
                        colors: [.white.opacity(0.25), .white.opacity(0.05)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)

            Spacer()

            // Right Actions: Profiles Dropdown Menu & Settings Button
            HStack(spacing: 8) {
                Menu {
                    Text("Perfil Térmico Activo".localized)
                    Divider()
                    Text("Inteligente".localized)
                    ForEach(monitor.profileStore.adaptiveProfiles) { profile in
                        Button {
                            monitor.activateProfile(profile)
                        } label: {
                            HStack {
                                Text(profile.name.localized)
                                if monitor.profileStore.selectedProfileID == profile.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    if !monitor.profileStore.fixedSpeedProfiles.isEmpty {
                        Divider()
                        Text("Manual".localized)
                        ForEach(monitor.profileStore.fixedSpeedProfiles) { profile in
                            Button {
                                monitor.activateProfile(profile)
                            } label: {
                                HStack {
                                    Text(profile.name.localized)
                                    if let fixedRPM = profile.fixedSpeedRPM {
                                        Text("(\(fixedRPM) RPM)")
                                    }
                                    if monitor.profileStore.selectedProfileID == profile.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .semibold))
                        Text(monitor.profileStore.selectedProfile?.name.localized ?? "Perfil".localized)
                            .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)

                if !monitor.canControlFans {
                    Button {
                        if monitor.hasAcceptedCurrentAgreement {
                            monitor.installPrivilegedHelper()
                        } else {
                            showUserAgreement = true
                        }
                    } label: {
                        Label("Autorizar".localized, systemImage: "lock.shield")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }

                Button {
                    openSettings()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
                .help("Abrir ajustes".localized)
            }
            .padding(.trailing, 14)
        }
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(.ultraThinMaterial.opacity(0.92))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1)
        }
    }

    // MARK: - Data and actions

    private var controlAlertBinding: Binding<Bool> {
        Binding(
            get: { monitor.controlErrorMessage != nil },
            set: { if !$0 { monitor.controlErrorMessage = nil } }
        )
    }

    private var filteredSensors: [TemperatureSensor] {
        guard let selectedSensorCategory else { return monitor.sensors }
        return monitor.sensors.filter { $0.category == selectedSensorCategory }
    }

    private var chartHistory: [TemperatureDataPoint] {
        let cutoff = Date().addingTimeInterval(-historyWindow.interval)
        return monitor.temperatureHistory.filter { $0.timestamp >= cutoff }
    }

    private var rpmHistory: [FanRPMDataPoint] {
        let cutoff = Date().addingTimeInterval(-historyWindow.interval)
        return (monitor.actualRPMHistory + monitor.targetRPMHistory)
            .filter { $0.timestamp >= cutoff }
            .sorted { $0.timestamp < $1.timestamp }
    }

    private var chartLearningEvents: [LearningTimelineEvent] {
        let cutoff = Date().addingTimeInterval(-historyWindow.interval)
        return monitor.learningEngine.recentEvents.filter { $0.timestamp >= cutoff }
    }

    private var maxTemperature: Double {
        chartHistory.map(\.temperature).max() ?? monitor.maxTemperature
    }

    private var historyAccessibilitySummary: String {
        let minimum = chartHistory.map(\.temperature).min() ?? monitor.compositeTemperature
        return "Intervalo %@ · mínimo %@ °C · pico %@ °C · %d eventos inteligentes".localized(
            historyWindow.label,
            String(format: "%.1f", minimum),
            String(format: "%.1f", maxTemperature),
            chartLearningEvents.count
        )
    }

    private func rpmSeriesName(_ id: String) -> String {
        id == "rpm.target" ? "RPM objetivo".localized : "RPM real".localized
    }

    private func eventIcon(_ event: LearningTimelineEvent) -> String {
        switch event.kind {
        case .observation: "checkmark.circle.fill"
        case .prediction: "sparkles"
        case .control: "fan.fill"
        case .recovery: "arrow.clockwise.icloud.fill"
        }
    }

    private func eventColor(_ event: LearningTimelineEvent) -> Color {
        switch event.kind {
        case .observation: .green
        case .prediction: .purple
        case .control: .cyan
        case .recovery: .orange
        }
    }

    private var panelStatusText: String {
        switch selectedTab {
        case .sensors: return "\(monitor.sensors.count) \("sensores activos".localized)"
        case .history: return "Actualización en tiempo real".localized
        case .physical: return "Arquitectura térmica".localized
        }
    }

    private var panelStatusIcon: String {
        switch selectedTab {
        case .sensors: "sensor.fill"
        case .history: "clock.arrow.trianglehead.counterclockwise.rotate.90"
        case .physical: "memorychip"
        }
    }

    private var availableStatusCategories: [SensorCategory] {
        // Keep the summary geometry stable between Mac models. Missing SMC
        // channels stay visible as explicit placeholders instead of collapsing
        // a column and shifting every card.
        [.cpu, .gpu, .ssd, .battery]
    }

    private var availableSensorCategories: [SensorCategory] {
        SensorCategory.allCases.filter { category in
            monitor.sensors.contains { $0.category == category }
        }
    }

    private func sensorName(for id: String) -> String {
        if id == ThermalHistorySeriesID.maximum { return "Punto más caliente".localized }
        if id == ThermalHistorySeriesID.composite { return "Temperatura compuesta".localized }
        return monitor.sensors.first(where: { $0.id == id })?.name ?? id
    }

    private func tempColor(_ temp: Double) -> Color {
        switch temp {
        case ..<50: .blue
        case 50..<70: .green
        case 70..<85: .orange
        default: .red
        }
    }

    private func applyPreset(_ preset: DeckPreset) {
        switch preset {
        case .automatic:
            for fan in monitor.fans { monitor.setFanMode(fan.id, mode: .auto) }
        case .smart:
            selectProfile(named: "Equilibrado")
            monitor.activateSmartMode()
        case .gamer:
            selectProfile(named: "Gamer")
            monitor.activateSmartMode()
        case .silent:
            selectProfile(named: "Silencioso")
            monitor.activateSmartMode()
        case .performance:
            selectProfile(named: "Rendimiento")
            monitor.activateSmartMode()
        case .maximum:
            applyManualPercentage(1)
        }
    }

    private func applyManualPercentage(_ percentage: Double) {
        for fan in monitor.fans {
            let rpm = fan.minimumRPM + (fan.maximumRPM - fan.minimumRPM) * percentage
            monitor.setFanTargetRPM(fan.id, rpm: rpm)
        }
    }

    private func isPresetActive(_ preset: DeckPreset) -> Bool {
        guard !monitor.fans.isEmpty else { return false }
        switch preset {
        case .automatic:
            return monitor.fans.allSatisfy { $0.mode == .auto }
        case .smart:
            guard let profile = monitor.profileStore.selectedProfile else { return false }
            return monitor.fans.allSatisfy { $0.mode == .smart || $0.mode == .gamer } &&
                profile.fixedSpeedRPM == nil &&
                !["Silencioso", "Rendimiento", "Gamer"].contains(profile.name)
        case .gamer:
            return monitor.fans.allSatisfy { $0.mode == .smart || $0.mode == .gamer } &&
                monitor.profileStore.selectedProfile?.name == "Gamer"
        case .silent:
            return monitor.fans.allSatisfy { $0.mode == .smart || $0.mode == .gamer } &&
                monitor.profileStore.selectedProfile?.name == "Silencioso"
        case .performance:
            return monitor.fans.allSatisfy { $0.mode == .smart || $0.mode == .gamer } &&
                monitor.profileStore.selectedProfile?.name == "Rendimiento"
        case .maximum:
            return manualTargetFraction >= 0.95
        }
    }

    private func selectProfile(named name: String) {
        if let profile = monitor.profileStore.profiles.first(where: { $0.name == name }) {
            monitor.profileStore.selectedProfileID = profile.id
        }
    }

    private var manualTargetFraction: Double {
        let manualFans = monitor.fans.filter { $0.mode == .manual }
        guard manualFans.count == monitor.fans.count, !manualFans.isEmpty else { return -1 }
        let fractions = manualFans.map { fan -> Double in
            guard fan.maximumRPM > fan.minimumRPM else { return 0 }
            return ((fan.targetRPM ?? fan.actualRPM) - fan.minimumRPM) / (fan.maximumRPM - fan.minimumRPM)
        }
        return fractions.reduce(0, +) / Double(fractions.count)
    }

    private func temperatureColor(_ temperature: Double) -> Color {
        switch temperature {
        case ..<55: .green
        case ..<75: .yellow
        case ..<88: .orange
        default: .red
        }
    }

    private func headroomColor(_ fraction: Double) -> Color {
        switch fraction {
        case 0.6...: .green
        case 0.3...: .orange
        default: .red
        }
    }

    private func headroomDescription(_ fraction: Double) -> String {
        switch fraction {
        case 0.72...: return "Sistema fresco · máxima reserva disponible".localized
        case 0.42...: return "Rendimiento equilibrado".localized
        case 0.18...: return "Carga térmica elevada".localized
        default: return "Refrigeración prioritaria".localized
        }
    }
}

// MARK: - Supporting views

private struct ThermalContributorCard: View {
    @ObservedObject var monitor: ProcessMonitorService

    private var accentColor: Color {
        monitor.heavyProcessDetected ? .orange : .cyan
    }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: monitor.heavyProcessDetected ? "flame.fill" : "waveform.path.ecg")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(accentColor)
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 6) {
                Text("Fuentes de carga".localized)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if monitor.thermalContributors.isEmpty {
                    Text("Sin carga relevante".localized)
                        .font(.subheadline.weight(.medium))
                } else {
                    ForEach(monitor.thermalContributors) { contributor in
                        HStack(spacing: 8) {
                            Text(contributor.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            Text("%d %% CPU".localized(Int((contributor.cpuFraction * 100).rounded())))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(
                                    monitor.heavyProcessDetected &&
                                        monitor.detectedProcessName == contributor.name
                                        ? .orange
                                        : .secondary
                                )
                        }
                    }
                }
            }
        }
        .padding(10)
        .glassEffect(
            .regular.tint(accentColor.opacity(monitor.heavyProcessDetected ? 0.12 : 0.05)),
            in: RoundedRectangle(cornerRadius: 15, style: .continuous)
        )
        .help("Mide el uso real de CPU de cada app y sus procesos auxiliares.".localized)
    }
}

private struct DeckAmbientBackground: View {
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(
                colors: [.cyan.opacity(0.10), .clear],
                center: .topLeading,
                startRadius: 0,
                endRadius: 650
            )
            RadialGradient(
                colors: [.purple.opacity(0.08), .clear],
                center: .bottomTrailing,
                startRadius: 0,
                endRadius: 720
            )
        }
        .ignoresSafeArea()
    }
}

private struct ThermalSummaryGlassCard: View {
    let category: SensorCategory
    let value: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: category.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(category.accentColor)
                Spacer()
                Circle()
                    .fill(value == nil ? Color.secondary : Color.green)
                    .frame(width: 6, height: 6)
            }

            if let value {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(value, format: .number.precision(.fractionLength(1)))
                        .font(.title2.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: value))
                    Text("°C")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(category == .ssd ? "No expuesto".localized : "—")
                    .font(category == .ssd ? .caption.weight(.semibold) : .title2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .help(
                        category == .ssd
                            ? "Este Mac no publica un sensor SSD accesible mediante SMC; no es una falla de la unidad.".localized
                            : "Sensor no disponible".localized
                    )
            }

            Text(category.displayName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint(
            category == .ssd && value == nil
                ? "Este modelo de Mac no expone temperatura SSD a aplicaciones.".localized
                : ""
        )
    }
}

private struct SensorTelemetryRow: View {
    let sensor: TemperatureSensor

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: sensor.icon)
                .foregroundStyle(sensor.category.accentColor)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(sensor.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(sensor.category.displayName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 16)

            ProgressView(value: min(max(sensor.temperature / 100, 0), 1))
                .tint(sensor.temperatureColor)
                .frame(maxWidth: 180)

            Text(sensor.formattedTemperature)
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(sensor.temperatureColor)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
