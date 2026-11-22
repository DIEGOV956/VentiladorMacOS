// DashboardView.swift
// Mac Control Deck with native materials, semantic surfaces, and controls.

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
    var isWelcomePresented = false
    @Environment(\.appTheme) private var theme
    @EnvironmentObject private var monitor: FanMonitorService
    @Environment(\.openSettings) private var openSettings
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotionEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ObservedObject private var langManager = LanguageManager.shared

    @AppStorage("dashboardSelectedTab") private var selectedTab: DeckTab = .physical
    @State private var selectedSensorCategory: SensorCategory?
    @State private var showUserAgreement = false
    @State private var showCreateProfileSheet = false
    @State private var showLearningInsights = false
    @AppStorage("dashboardHistoryWindow") private var historyWindow: HistoryWindow = .oneDay
    @State private var collapsedCategories: Set<SensorCategory> = [.other, .ambient, .memory, .ssd, .battery]
    @State private var showsCalculatedReadings = false
    @State private var showsUnverifiedReadings = false
    @State private var sensorSearch = ""
    @State private var collapsedSearchCategories: Set<SensorCategory> = []
    @State private var showsSearchCalculatedReadings = true
    @State private var showsSearchUnverifiedReadings = true
    @State private var selectedHistoryDate: Date?
    @FocusState private var isSensorSearchFocused: Bool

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
        .tint(theme.accent)
        .transaction { transaction in
            guard !allowsLiveAnimation else { return }
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .onAppear { normalizeSelectedSensorCategory() }
        .onChange(of: monitor.sensors.map(\.id)) { _, _ in
            normalizeSelectedSensorCategory()
        }
        .onChange(of: sensorSearch) { _, _ in
            collapsedSearchCategories = []
            showsSearchCalculatedReadings = true
            showsSearchUnverifiedReadings = true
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
                        .symbolRenderingMode(.hierarchical)
                    Spacer()
                    Button("Cerrar".localized) { showLearningInsights = false }
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                        .help("Cierra esta ventana (Esc)".localized)
                }
                .padding()
                Divider()
                LearningInsightsView(engine: monitor.learningEngine)
            }
            .frame(width: 720, height: 700)
        }
        .onAppear {
            synchronizeDashboardActivity()
        }
        .onChange(of: controlActiveState) { _, _ in
            synchronizeDashboardActivity()
        }
        .onDisappear { monitor.isDashboardVisible = false }
        .focusedSceneValue(\.dashboardActions, dashboardCommandsBlocked ? nil : DashboardActions(
            showSensors: { selectedTab = .sensors },
            showHistory: { selectedTab = .history },
            showPhysicalMap: { selectedTab = .physical },
            searchSensors: {
                selectedTab = .sensors
                isSensorSearchFocused = true
            },
            showLearning: { showLearningInsights = true },
            createProfile: { showCreateProfileSheet = true }
        ))
    }

    // MARK: - Control deck

    private var dashboardCommandsBlocked: Bool {
        isWelcomePresented || showUserAgreement || showCreateProfileSheet ||
            showLearningInsights
    }

    private var controlDeck: some View {
        VStack(spacing: 0) {
            WindowDragArea()
                .frame(height: 24)
                .accessibilityHidden(true)

            brandHeader
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

            ScrollView {
                VStack(spacing: 8) {
                    thermalHeadroomCard
                    ThermalContributorCard(monitor: monitor.processMonitor)

                    if !monitor.canControlFans || monitor.isWriteRestricted {
                        controlAccessCard
                    }

                    controlErrorNotice

                    if monitor.fans.isEmpty {
                        fanlessCard
                    } else {
                        VStack(spacing: 8) {
                            ForEach(monitor.fans) { fan in
                                FanCardView(
                                    fan: fan,
                                    canControl: FanMenuControlState(monitor: monitor).canActivateProfile,
                                    isApplying: monitor.pendingFanControls.contains(fan.id),
                                    onModeChanged: { monitor.setFanMode(fan.id, mode: $0) },
                                    onTargetRPMChanged: { monitor.setFanTargetRPM(fan.id, rpm: $0) },
                                    onThermalBindingChanged: { monitor.setThermalBinding(for: fan.id, binding: $0) },
                                    allowsLiveAnimation: allowsLiveAnimation,
                                    manualTargetStatus: monitor.manualTargetStatus(for: fan.id),
                                    isFanTestRunning: monitor.isFanTestRunning
                                )
                            }

                            if monitor.fans.contains(where: { $0.mode == .smart || $0.mode == .gamer }) {
                                smartProfilesSection
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            // The intelligent card can extend below the initial viewport;
            // automatic indicators make that continuation discoverable while
            // preserving the clean deck when the panel is idle.
            .scrollIndicators(.automatic)
            .scrollEdgeEffectStyle(.hard, for: .top)
        }
        .background {
            if reduceTransparency {
                AppPalette.canvas
            } else {
                VisualEffectView(material: .sidebar, blendingMode: .behindWindow)
                    .overlay(AppPalette.canvas.opacity(0.94))
            }
        }
    }

    private func synchronizeDashboardActivity() {
        // A suppressed SwiftUI Window can instantiate its content and call
        // onAppear without ever becoming visible. Treat only the key window as
        // foreground work so hidden/minimized dashboards cannot keep display-
        // link animations and foreground SMC polling alive.
        monitor.isDashboardVisible = controlActiveState == .key
    }

    private var allowsLiveAnimation: Bool {
        DashboardAnimationPolicy.allowsLiveAnimation(
            isDashboardActive: monitor.isDashboardVisible,
            reduceMotionEnabled: reduceMotionEnabled
        )
    }

    private var brandHeader: some View {
        HStack(spacing: 10) {
            AppBrandIconView(size: 28)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text("VENTILADOR".localized)
                        .font(.system(size: 13, weight: .bold, design: .default))
                    Text(AppMetadata.version)
                        .font(.system(size: 10, weight: .bold, design: .default))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(theme.subtleFill))
                        .foregroundStyle(theme.accent)
                }
                Text("Mac Control Deck".localized)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(AppPalette.secondaryText)
            }

            WindowDragArea()
                .accessibilityHidden(true)

            Circle()
                .fill(monitor.hasThermalConnection ? AppPalette.successText : AppPalette.dangerText)
                .frame(width: 8, height: 8)

                .help(monitor.thermalConnectionDescription.localized)
                .accessibilityLabel(monitor.thermalConnectionDescription.localized)
        }
        .frame(height: 32)
        .background(WindowDragArea())
    }

    private var smartProfilesSection: some View {
        let evaluation = monitor.controlEvaluationSummary
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Label("Inteligencia térmica".localized, systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(theme.accent)
                Spacer()
                if monitor.isAdaptiveSafetyFallbackActive {
                    Text("Respaldo seguro".localized)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AppPalette.warningText.opacity(0.10), in: Capsule())
                        .foregroundStyle(AppPalette.warningText)
                }
            }
            Text("Equilibra silencio, temperatura y rendimiento automáticamente. Aprende de la carga y activa una respuesta de juego cuando hace falta.".localized)
                .font(.caption)
                .foregroundStyle(AppPalette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            if !monitor.hardwareCalibration.explanation.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                        .font(.system(size: 10.5))
                        .symbolRenderingMode(.hierarchical)
                        .accessibilityHidden(true)
                    Text(monitor.hardwareCalibration.explanation.localized)
                        .font(.system(size: 10.5, weight: .medium))
                    Spacer()
                    if let mae = evaluation.forecastMAECelsius {
                        Text("Error %@ °C".localized(String(format: "%.1f", mae)))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(AppPalette.secondaryText)
                    }
                }
                .foregroundStyle(AppPalette.secondaryText)
            }

            learningProgressStrip
        }
        .padding(10)
        .background(
            AppPalette.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder((monitor.isAdaptiveSafetyFallbackActive ? AppPalette.warningText : theme.accent).opacity(0.2), lineWidth: 1)
        )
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
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(theme.accent)
                        .symbolEffect(
                            .pulse,
                            isActive: DashboardAnimationPolicy.shouldPulseLearningIndicator(
                                isDashboardActive: monitor.isDashboardVisible,
                                isObserving: activity.isObserving,
                                reduceMotionEnabled: reduceMotionEnabled
                            )
                        )
                        .contentTransition(.symbolEffect(.replace))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(AppPalette.secondaryText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Text(activity.isObserving
                         ? "\(Int(activity.progressToNextCheckpoint * 100))%"
                         : "\(Int(maturity * 100))%")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(theme.accent)

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(AppPalette.secondaryText)
                        .accessibilityHidden(true)
                }

                ProgressView(
                    value: activity.isObserving ? activity.progressToNextCheckpoint : maturity
                )
                .tint(theme.accent)
                .accessibilityHidden(true)
            }
            .padding(8)
            .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help("Ver cómo aprende el motor inteligente (⌘5)".localized)
        .accessibilityLabel("\(title): \(detail)")
        .accessibilityValue(activity.isObserving
            ? "\(Int(activity.progressToNextCheckpoint * 100)) %"
            : "\(Int(maturity * 100)) %")
        .accessibilityHint("Abre la ventana detallada del motor inteligente local".localized)
    }

    private var thermalHeadroomCard: some View {
        let fraction = ThermalHeadroom.fraction(for: monitor.compositeTemperature)
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("Reserva térmica".localized, systemImage: "gauge.with.dots.needle.50percent")
                    .font(.caption.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(AppPalette.secondaryText)
                Spacer()
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: fraction))
                    .foregroundStyle(fraction < 0.3 ? AppPalette.textColor(for: headroomColor(fraction)) : .primary)
            }

            ProgressView(value: fraction)
                .tint(fraction < 0.3 ? headroomColor(fraction) : theme.accent)
                .accessibilityHidden(true)

            Text(headroomDescription(fraction).localized)
                .font(.caption)
                .foregroundStyle(AppPalette.secondaryText)
        }
        .padding(10)
        .background(
            AppPalette.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AppPalette.separator, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Reserva térmica".localized)
        .accessibilityValue("\(Int(fraction * 100)) %, \(headroomDescription(fraction).localized)")
    }

    /// A background control failure must never present an alert on this scene:
    /// SwiftUI would reveal even a suppressed dashboard and promote it to the Dock.
    @ViewBuilder
    private var controlErrorNotice: some View {
        if let error = monitor.controlErrorMessage {
            VStack(alignment: .leading, spacing: 6) {
                Label("No se pudo cambiar la velocidad".localized, systemImage: "exclamationmark.circle")
                    .font(.subheadline.weight(.semibold))
                Text(error.localized)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .foregroundStyle(AppPalette.dangerText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13)
            .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("fan-control-error-notice")
        }
    }

    private var controlAccessCard: some View {
        let telemetryUnavailable = !monitor.isThermalTelemetryFresh
        let systemSafety = monitor.isSystemThermalSafetyActive || monitor.isSystemThermalHandoffInProgress
        let limitsUnavailable = monitor.hasUnavailableFanLimits
        let recoveryPending = monitor.isAutomaticRecoveryPending
        return HStack(spacing: 10) {
            Image(systemName: telemetryUnavailable ? "sensor.tag.radiowaves.forward.slash" : (monitor.hasAcceptedCurrentAgreement ? "lock.shield.fill" : "doc.text.fill"))
                .font(.title3)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(AppPalette.warningText)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text((systemSafety ? "Control térmico de macOS" : recoveryPending ? "Recuperación de Automático pendiente" : limitsUnavailable ? "Límites de RPM no disponibles" : telemetryUnavailable ? "Señal térmica crítica no disponible" : (monitor.hasAcceptedCurrentAgreement ? "Control en modo lectura" : "Acuerdo pendiente")).localized)
                    .font(.subheadline.weight(.semibold))
                Text((systemSafety ? "macOS informa de un estado térmico crítico" : recoveryPending ? "Esperando confirmación del controlador" : limitsUnavailable ? "Esperando mínimos y máximos válidos del SMC" : telemetryUnavailable ? "La app mantiene Automático hasta recuperar CPU/GPU" : (monitor.hasAcceptedCurrentAgreement ? "Autoriza para cambiar las RPM" : "Revisa las condiciones del control SMC")).localized)
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
            }

            Spacer()

            if !telemetryUnavailable && !systemSafety && !limitsUnavailable && !recoveryPending {
                Button((monitor.hasAcceptedCurrentAgreement ? "Autorizar" : "Revisar").localized) {
                    if monitor.hasAcceptedCurrentAgreement {
                        monitor.installPrivilegedHelper()
                    } else {
                        showUserAgreement = true
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accentFill)
                .controlSize(.small)
                .disabled(monitor.isInstallingHelper)
                .help(monitor.hasAcceptedCurrentAgreement ? "Instalar componente privilegiado para control manual (SMC)".localized : "Revisar y aceptar acuerdo de usuario".localized)
                .accessibilityHint(monitor.hasAcceptedCurrentAgreement ? "Solicita autorización del sistema para controlar ventiladores".localized : "Abre los términos de servicio y privacidad".localized)
            }
        }
        .padding(13)
        .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AppPalette.warningText, lineWidth: 1)
        }
    }

    private var fanlessCard: some View {
        ContentUnavailableView(
            (monitor.reportedFanCount == 0 ? "Refrigeración pasiva" : "Ventiladores no disponibles").localized,
            systemImage: "fan.slash",
            description: Text(monitor.fanAvailabilityDescription.localized)
        )
        .symbolRenderingMode(.hierarchical)
        .frame(maxWidth: .infinity, minHeight: 170)
        .background(
            .ultraThinMaterial,
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(AppPalette.separator, lineWidth: 0.6)
        }
    }

    // MARK: - Main deck

    private var mainDeck: some View {
        VStack(spacing: 16) {
            VStack(spacing: 0) {
                WindowDragArea()
                    .frame(height: 24)
                    .accessibilityHidden(true)
                mainDeckTopBar
            }
            .background(WindowDragArea())

            statusGrid
            contentPanel
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }

    private var mainDeckTopBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                deckTabPicker.fixedSize(horizontal: true, vertical: false)
                WindowDragArea()
                    .frame(minWidth: 8)
                    .accessibilityHidden(true)
                mainDeckActions.fixedSize(horizontal: true, vertical: false)
            }
            .frame(height: 32)

            VStack(alignment: .leading, spacing: 8) {
                deckTabPicker
                HStack {
                    WindowDragArea().accessibilityHidden(true)
                    mainDeckActions
                }
                .frame(height: 32)
            }
            .frame(height: 72)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(WindowDragArea())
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
        .controlSize(.regular)
        .tint(theme.accentFill)
        .accessibilityLabel("Vistas del panel".localized)
        .accessibilityHint("Alterna entre telemetría de sensores (⌘1), historial (⌘2) y mapa físico (⌘3)".localized)
        .help("Cambiar vista: Sensores (⌘1), Historial (⌘2), Mapa físico (⌘3)".localized)
    }

    private var mainDeckActions: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                    // SMC Status
                    HStack(spacing: 5) {
                        Circle()
                            .fill(monitor.hasThermalConnection ? AppPalette.successText : AppPalette.warningText)
                            .frame(width: 6, height: 6)

                            .accessibilityHidden(true)
                        Text(monitor.thermalConnectionDescription.localized)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(AppPalette.secondaryText)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(AppPalette.surface, in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(monitor.thermalConnectionDescription.localized)
                    .help(monitor.thermalConnectionDescription.localized)

                    CoolingProfilePicker(monitor: monitor) {
                        showCreateProfileSheet = true
                    }
                    .help("Seleccionar o crear un perfil de ventilación (⌘N)".localized)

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
                                .symbolRenderingMode(.hierarchical)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(theme.accentFill)
                        .controlSize(.small)
                        .help("Autorizar control SMC para modificar velocidad de ventiladores".localized)
                        .accessibilityHint("Instala el asistente privilegiado con autorización del sistema".localized)
                    }

                    // Learning Insights Button
                    Button {
                        showLearningInsights = true
                    } label: {
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 13, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(theme.accent)
                            .frame(width: 32, height: 32)
                            .appControlGlass(in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Modelos de aprendizaje e inteligencia térmica (⌘5)".localized)
                    .accessibilityLabel("Modelos de aprendizaje e inteligencia térmica".localized)
                    .accessibilityHint("Abre el panel del motor de aprendizaje inteligente local".localized)

                    // Settings Button
                    Button {
                        AppDelegate.openSettings(using: openSettings)
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(AppPalette.secondaryText)
                            .frame(width: 32, height: 32)
                            .appControlGlass(in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Abrir ajustes (⌘,)".localized)
                    .accessibilityLabel("Abrir ajustes".localized)
                    .accessibilityHint("Abre la ventana de configuración y preferencias".localized)
            }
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
                    .foregroundStyle(AppPalette.secondaryText)

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppPalette.insetSurface, in: Rectangle())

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
        .background(
            AppPalette.surface,
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(AppPalette.separator, lineWidth: 1)
        )
    }

    fileprivate struct CategorySensorGroup: Identifiable {
        let category: SensorCategory
        let sensors: [TemperatureSensor]
        let peakTemperature: Double
        var id: String { category.rawValue }
    }

    private func groupedSensors(in snapshot: SensorBrowserSnapshot) -> [CategorySensorGroup] {
        return SensorCategory.allCases.compactMap { cat in
            guard let catSensors = snapshot.hardwareByCategory[cat] else { return nil }
            let peak = catSensors.reduce(0.0) { maximum, sensor in
                guard monitor.isSensorFresh(sensor.id), sensor.temperature.isFinite else { return maximum }
                return max(maximum, sensor.temperature)
            }
            return CategorySensorGroup(category: cat, sensors: catSensors, peakTemperature: peak)
        }
    }

    private var sensorsPanel: some View {
        let snapshot = SensorBrowserSnapshot(sensors: monitor.sensors,
            query: SensorBrowserQuery(sensorSearch), category: selectedSensorCategory)
        return VStack(spacing: 0) {
            compositeTemperatureStrip
                .padding([.horizontal, .top], 16)

            sensorBrowserToolbar(readingCount: snapshot.count)
                .padding(16)

            Divider()
                .padding(.horizontal, 16)

            ScrollView {
                LazyVStack(spacing: 10) {
                    if !monitor.isUsingSimulatedTelemetry {
                        Text("Canales reportados por macOS. El recuento no equivale a sensores físicos únicos; la clasificación por componente es orientativa.".localized)
                            .font(.caption)
                            .foregroundStyle(AppPalette.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if snapshot.isEmpty {
                        ContentUnavailableView {
                            Label((isSearchingSensors ? "Sin coincidencias" : "Sin lecturas disponibles").localized,
                                  systemImage: isSearchingSensors ? "magnifyingglass" : "sensor.tag.radiowaves.forward.slash")
                        } description: {
                            Text((isSearchingSensors
                                  ? "Prueba con otro nombre, clave SMC o categoría."
                                  : "Las lecturas aparecerán cuando el Mac publique datos de sensores.").localized)
                        } actions: {
                            if isSearchingSensors || selectedSensorCategory != nil {
                                Button("Restablecer filtros".localized) {
                                    sensorSearch = ""
                                    selectedSensorCategory = nil
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 180)
                    } else if selectedSensorCategory != nil {
                        VStack(spacing: 3) {
                            ForEach(snapshot.hardwareChannels) { sensor in
                                SensorTelemetryRow(
                                    sensor: sensor,
                                    isFresh: monitor.isSensorFresh(sensor.id)
                                )
                            }
                        }
                    } else {
                        ForEach(groupedSensors(in: snapshot)) { group in
                            CategorySensorsCardView(
                                group: group,
                                isCollapsed: (isSearchingSensors ? collapsedSearchCategories : collapsedCategories).contains(group.category),
                                peakColor: temperatureColor(group.peakTemperature),
                                isFresh: { monitor.isSensorFresh($0) },
                                onToggle: {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        if isSearchingSensors {
                                            if collapsedSearchCategories.contains(group.category) {
                                                collapsedSearchCategories.remove(group.category)
                                            } else {
                                                collapsedSearchCategories.insert(group.category)
                                            }
                                        } else if collapsedCategories.contains(group.category) {
                                            collapsedCategories.remove(group.category)
                                        } else {
                                            collapsedCategories.insert(group.category)
                                        }
                                    }
                                }
                            )
                        }
                    }
                    if !snapshot.calculatedReadings.isEmpty {
                        derivedReadingsSection(
                            title: "Valores calculados",
                            detail: "Promedios y máximos derivados de otras lecturas; no son sensores físicos.",
                            readings: snapshot.calculatedReadings,
                            isExpanded: searchExpansion($showsCalculatedReadings, temporary: $showsSearchCalculatedReadings)
                        )
                    }
                    if !snapshot.unverifiedReadings.isEmpty {
                        derivedReadingsSection(
                            title: "Origen no identificado",
                            detail: "Estas lecturas no tienen un origen de hardware verificado.",
                            readings: snapshot.unverifiedReadings,
                            isExpanded: searchExpansion($showsUnverifiedReadings, temporary: $showsSearchUnverifiedReadings)
                        )
                    }
                }
                .padding(16)
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
        }
    }

    private func sensorBrowserToolbar(readingCount: Int) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Buscar nombre, clave u origen".localized, text: $sensorSearch)
                    .textFieldStyle(.plain)
                    .focused($isSensorSearchFocused)
                    .accessibilityLabel("Buscar sensores".localized)
                    .onExitCommand { sensorSearch = "" }
                if !sensorSearch.isEmpty {
                    Button {
                        sensorSearch = ""
                        isSensorSearchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Borrar búsqueda".localized)
                    .help("Borrar búsqueda".localized)
                }
            }
            .padding(.horizontal, 10)
            .frame(minWidth: 140, minHeight: 32)
            .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isSensorSearchFocused ? theme.accent : AppPalette.separator,
                                  lineWidth: isSensorSearchFocused ? 2 : 1)
            }

            Picker("Categoría".localized, selection: $selectedSensorCategory) {
                Text("Todos".localized).tag(nil as SensorCategory?)
                ForEach(availableSensorCategories, id: \.self) { category in
                    Text(category.displayName).tag(category as SensorCategory?)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .accessibilityLabel("Filtrar por categoría de sensor".localized)

            Text((readingCount == 1 ? "%d lectura" : "%d lecturas").localized(readingCount))
                .font(.caption.monospacedDigit())
                .foregroundStyle(AppPalette.secondaryText)
                .fixedSize()
        }
    }

    private func searchExpansion(_ stored: Binding<Bool>, temporary: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { isSearchingSensors ? temporary.wrappedValue : stored.wrappedValue },
                set: {
                    if isSearchingSensors { temporary.wrappedValue = $0 }
                    else { stored.wrappedValue = $0 }
                })
    }

    private func derivedReadingsSection(
        title: String, detail: String, readings: [TemperatureSensor], isExpanded: Binding<Bool>
    ) -> some View {
        DisclosureGroup(isExpanded: isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text(detail.localized)
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(readings) { sensor in
                    SensorTelemetryRow(sensor: sensor, isFresh: monitor.isSensorFresh(sensor.id))
                }
            }
            .padding(.top, 8)
        } label: {
            HStack {
                Text(title.localized).font(.subheadline.weight(.semibold))
                Text((readings.count == 1 ? "%d lectura" : "%d lecturas").localized(readings.count))
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
            }
        }
        .padding(12)
        .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(AppPalette.separator.opacity(0.4), lineWidth: 1)
        }
    }

    private var compositeTemperatureStrip: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.path.ecg")
                .font(.title3.weight(.semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Temperatura compuesta".localized)
                    .font(.headline)
                Text("Valor calculado con las lecturas térmicas disponibles".localized)
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
            }

            Spacer()

            Text(monitor.isThermalTelemetryFresh ? String(format: "%.1f", monitor.compositeTemperature) : "—")
                .font(.title2.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(temperatureColor(monitor.compositeTemperature))
                .contentTransition(.numericText(value: monitor.compositeTemperature))
            Text("°C")
                .font(.subheadline)
                .foregroundStyle(AppPalette.secondaryText)
        }
        .padding(14)
        .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var historyPanel: some View {
        // Materialize each filtered series once per render instead of scanning
        // the retained history again for every axis, mark and summary label.
        let chartHistory = self.chartHistory
        let rpmHistory = self.rpmHistory
        let chartLearningEvents = self.chartLearningEvents
        let timeDomain = HistoryChartInspection.timeDomain(
            timestamps: chartHistory.map(\.timestamp) + rpmHistory.map(\.timestamp) + chartLearningEvents.map(\.timestamp)
        )
        let maximum = chartHistory.map(\.temperature).max() ?? 0
        let minimum = chartHistory.map(\.temperature).min() ?? 0
        let inspection = HistoryChartInspection.nearest(to: selectedHistoryDate, in: chartHistory)
        let summary = "Intervalo %@ · mínimo %@ °C · pico %@ °C · %d eventos inteligentes".localized(
            historyWindow.label, String(format: "%.1f", minimum),
            String(format: "%.1f", maximum), chartLearningEvents.count
        )
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Historial térmico".localized)
                            .font(.headline)
                        Text("Temperatura, RPM y decisiones del motor inteligente".localized)
                            .font(.caption)
                            .foregroundStyle(AppPalette.secondaryText)
                    }
                    Spacer()
                    Picker("Intervalo".localized, selection: $historyWindow) {
                        ForEach(HistoryWindow.allCases) { window in
                            Text(window.label).tag(window)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.regular)
                    .tint(theme.accentFill)
                    .frame(width: 230)
                    .help("Seleccionar ventana de tiempo para el gráfico de historial".localized)
                    .accessibilityLabel("Intervalo de tiempo del gráfico".localized)

                    if !chartHistory.isEmpty {
                        Label("Pico %d°C".localized(maximum.safeInt), systemImage: "flame.fill")
                            .font(.caption.weight(.semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(maximum >= 70 ? SensorVisualPolicy.temperatureTextColor(for: maximum) : .primary)
                    }
                }

                if !chartHistory.isEmpty {
                    if let inspection {
                        historyInspectionReadout(inspection)
                    }
                    let axis = ChartAxisLayout(values: chartHistory.map(\.temperature), height: 180, minimumSpan: 20)
                    Chart {
                        ForEach(chartHistory) { point in
                            LineMark(
                                x: .value("Hora", point.timestamp),
                                y: .value("Temperatura", point.temperature)
                            )
                        .foregroundStyle(by: .value("Serie térmica".localized, sensorName(for: point.sensorId)))
                            .interpolationMethod(.linear)
                            .lineStyle(StrokeStyle(lineWidth: 2,
                                dash: point.sensorId == ThermalHistorySeriesID.composite ? [5, 3] : []))
                        }
                        ForEach(chartLearningEvents.suffix(8)) { event in
                            RuleMark(x: .value("Evento inteligente", event.timestamp))
                                .foregroundStyle(eventColor(event).opacity(0.55))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        }
                        if selectedHistoryDate != nil, let inspection {
                            RuleMark(x: .value("Hora".localized, inspection.timestamp))
                                .foregroundStyle(Color.primary.opacity(0.5))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                                .accessibilityHidden(true)
                        }
                    }
                    .chartForegroundStyleScale([
                        sensorName(for: ThermalHistorySeriesID.maximum): theme.accent,
                        sensorName(for: ThermalHistorySeriesID.composite): AppPalette.chartSecondary
                    ])
                    .chartYScale(domain: axis.domain)
                    .chartXScale(domain: timeDomain)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: axis.ticks) { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let temperature = value.as(Double.self) {
                                    Text("\(temperature.safeInt)°")
                                        .font(.caption2)
                                        .monospacedDigit()
                                }
                            }
                        }
                    }
                    .frame(height: 260)
                    .chartOverlay { proxy in
                        historyChartOverlay(proxy: proxy, points: chartHistory)
                    }
                    .accessibilityLabel("Gráfico del historial térmico".localized)
                    .accessibilityValue(summary)
                    Text("Selecciona un punto del gráfico para consultar sus lecturas.".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                } else {
                    ContentUnavailableView("Sin datos suficientes".localized, systemImage: "chart.xyaxis.line")
                        .frame(maxWidth: .infinity, minHeight: 140)
                }

                if !rpmHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Respuesta de ventiladores".localized)
                            .font(.subheadline.weight(.semibold))
                        let axis = ChartAxisLayout(values: rpmHistory.map(\.rpm), height: 120, minimumSpan: 1000)
                        Chart(rpmHistory) { point in
                            LineMark(
                                x: .value("Hora", point.timestamp),
                                y: .value("RPM", point.rpm)
                            )
                            .foregroundStyle(by: .value("Serie", rpmSeriesName(point.seriesID)))
                            .interpolationMethod(.linear)
                            .lineStyle(StrokeStyle(lineWidth: 1.8,
                                dash: point.seriesID == "rpm.target" ? [5, 3] : []))
                        }
                        .chartForegroundStyleScale([
                            "RPM real".localized: theme.accent,
                            "RPM objetivo".localized: AppPalette.chartSecondary
                        ])
                        .chartYScale(domain: axis.domain)
                        .chartXScale(domain: timeDomain)
                        .chartYAxis {
                            AxisMarks(position: .leading, values: axis.ticks) { value in
                                AxisGridLine()
                                AxisValueLabel {
                                    if let rpm = value.as(Double.self) {
                                        Text(rpm.safeInt, format: .number)
                                            .font(.caption2)
                                            .monospacedDigit()
                                    }
                                }
                            }
                        }
                        .frame(height: 156)
                        .accessibilityLabel("Gráfico de RPM reales y objetivo".localized)
                    }
                }

                if !chartLearningEvents.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Actividad inteligente verificable".localized, systemImage: "brain.head.profile")
                            .font(.subheadline.weight(.semibold))
                            .symbolRenderingMode(.hierarchical)
                        ForEach(chartLearningEvents.suffix(6).reversed()) { event in
                            HStack(alignment: .top, spacing: 9) {
                                Image(systemName: eventIcon(event))
                                    .symbolRenderingMode(.hierarchical)
                                    .foregroundStyle(AppPalette.textColor(for: eventColor(event)))
                                    .frame(width: 18)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(event.title.localized)
                                            .font(.caption.weight(.semibold))
                                        Spacer()
                                        Text(event.timestamp, style: .time)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(AppPalette.secondaryText)
                                    }
                                    Text(event.localizedDetail)
                                        .font(.caption2)
                                        .foregroundStyle(AppPalette.secondaryText)
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    .padding(12)
                    .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 12))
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

    private func historyInspectionReadout(_ inspection: HistoryChartInspection) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text((selectedHistoryDate == nil ? "Última lectura" : "Lectura seleccionada").localized)
                    .font(.caption.weight(.semibold))
                Text(inspection.timestamp, format: .dateTime.month(.abbreviated).day().hour().minute().second())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AppPalette.secondaryText)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { historyInspectionValues(inspection) }
                VStack(alignment: .leading, spacing: 4) { historyInspectionValues(inspection) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func historyChartOverlay(proxy: ChartProxy, points: [TemperatureDataPoint]) -> some View {
        GeometryReader { geometry in
            let select: (CGPoint) -> Void = { location in
                guard let anchor = proxy.plotFrame else { return }
                let plot = geometry[anchor]
                guard plot.contains(location) else {
                    selectedHistoryDate = nil
                    return
                }
                let date: Date? = proxy.value(atX: location.x - plot.minX)
                selectedHistoryDate = HistoryChartInspection.nearest(to: date, in: points)?.timestamp
            }
            Color.clear
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { select($0.location) })
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        select(location)
                    case .ended:
                        selectedHistoryDate = nil
                    }
                }
        }
        .accessibilityHidden(true)
    }

    private func historyInspectionValues(_ inspection: HistoryChartInspection) -> some View {
        ForEach(inspection.readings) { point in
            Text("\(sensorName(for: point.sensorId)): \(String(format: "%.1f °C", point.temperature))")
                .font(.caption.monospacedDigit())
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    // MARK: - Data and actions

    private var isSearchingSensors: Bool { !SensorBrowserQuery(sensorSearch).isEmpty }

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
        case .observation, .prediction, .control: theme.accent
        case .recovery: AppPalette.warningText
        }
    }

    private var panelStatusText: String {
        if monitor.isUsingSimulatedTelemetry { return "Vista previa: datos simulados".localized }
        switch selectedTab {
        case .sensors:
            let count = monitor.freshSensors.filter(\.isHardwareChannel).count
            return (count == 1 ? "%d lectura activa" : "%d lecturas activas").localized(count)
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
        var categories: [SensorCategory] = [.cpu, .gpu]
        if monitor.representativeTemperature(for: .memory) != nil {
            categories.append(.memory)
        }
        if monitor.representativeTemperature(for: .ssd) != nil {
            categories.append(.ssd)
        }
        if monitor.representativeTemperature(for: .battery) != nil {
            categories.append(.battery)
        }
        return categories
    }

    private var availableSensorCategories: [SensorCategory] {
        SensorCategory.allCases.filter { category in
            monitor.sensors.contains { $0.isHardwareChannel && $0.category == category }
        }
    }

    private func normalizeSelectedSensorCategory() {
        guard let selectedSensorCategory,
              !availableSensorCategories.contains(selectedSensorCategory) else { return }
        self.selectedSensorCategory = nil
    }

    private func sensorName(for id: String) -> String {
        if id == ThermalHistorySeriesID.maximum { return "Punto más caliente".localized }
        if id == ThermalHistorySeriesID.composite { return "Temperatura compuesta".localized }
        return monitor.sensors.first(where: { $0.id == id })?.name ?? id
    }


    private func temperatureColor(_ temperature: Double) -> Color {
        SensorVisualPolicy.temperatureTextColor(for: temperature)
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

private struct DeckAmbientBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if reduceTransparency {
                AppPalette.canvas
            } else {
                VisualEffectView(material: .underWindowBackground, blendingMode: .behindWindow)
                    .overlay(AppPalette.canvas.opacity(0.94))
            }
        }
        .ignoresSafeArea()
    }
}

struct ThermalContributorCard: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var monitor: ProcessMonitorService

    private var accentColor: Color {
        theme.accent
    }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: monitor.heavyProcessDetected ? "flame.fill" : "waveform.path.ecg")
                .font(.system(size: 15, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(accentColor)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text("Fuentes de carga".localized)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppPalette.secondaryText)

                if !monitor.isEnabled {
                    Text("Monitoreo de apps desactivado".localized)
                        .font(.subheadline)
                        .foregroundStyle(AppPalette.secondaryText)
                } else if monitor.thermalContributors.isEmpty {
                    Text("Sin carga relevante".localized)
                        .font(.subheadline.weight(.medium))
                } else {
                    ForEach(monitor.thermalContributors) { contributor in
                        HStack(spacing: 8) {
                            Text(contributor.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text("%d %% CPU".localized(Int((contributor.cpuFraction * 100).rounded())))
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                                HStack(spacing: 4) {
                                    Text("%@ MiB".localized(String(format: "%.0f", contributor.residentMemoryMB)))
                                    if contributor.likelyGPUWorkload {
                                        Image(systemName: "square.stack.3d.up.fill")
                                            .symbolRenderingMode(.hierarchical)
                                            .help("Posible trabajo Metal/GPU (inferido)".localized)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .font(.caption2)
                            }
                            .foregroundStyle(
                                monitor.heavyProcessDetected &&
                                    monitor.detectedProcessName == contributor.name
                                    ? AppPalette.warningText
                                    : AppPalette.secondaryText
                            )
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(contributor.name): \(Int((contributor.cpuFraction * 100).rounded()))% CPU, \(String(format: "%.0f", contributor.residentMemoryMB)) MiB\(contributor.likelyGPUWorkload ? ", \("Posible trabajo Metal/GPU (inferido)".localized)" : "")")
                    }
                }
            }
        }
        // Expand before applying the container surface so the material follows
        // the full width of the control deck instead of remaining intrinsic.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            AppPalette.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AppPalette.separator, lineWidth: 1)
        )
        .help("CPU por árbol de procesos: 100 % equivale a un núcleo y puede superarse. Memoria residente en MiB; puede incluir páginas compartidas. La posible carga GPU se infiere por identidad de la app; no es un porcentaje medido.".localized)
    }
}

private struct ThermalSummaryGlassCard: View {
    @Environment(\.appTheme) private var theme
    let category: SensorCategory
    let value: Double?
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: category.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
                Spacer()
            }

            if let value {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(value, format: .number.precision(.fractionLength(1)))
                        .font(.title2.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: value))
                    Text("°C")
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }
            } else {
                Text(category == .ssd ? "No expuesto".localized : "—")
                    .font(category == .ssd ? .caption.weight(.semibold) : .title2.weight(.bold))
                    .foregroundStyle(AppPalette.secondaryText)
                    .help(
                        category == .ssd
                            ? "Este Mac no publica un sensor SSD accesible mediante SMC; no es una falla de la unidad.".localized
                            : "Sensor no disponible".localized
                    )
            }

            Text(category.displayName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppPalette.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .background(
            isHovered ? AppPalette.insetSurface : AppPalette.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(isHovered ? theme.accent : AppPalette.separator, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onHover { isHovered = $0 }
        .animation(.easeInOut(duration: 0.18), value: isHovered)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(category.displayName): \(value.map { String(format: "%.1f °C", $0) } ?? (category == .ssd ? "No expuesto".localized : "No disponible".localized))")
        .accessibilityHint(
            category == .ssd && value == nil
                ? "Este modelo de Mac no expone temperatura SSD a aplicaciones.".localized
                : ""
        )
    }
}

private struct SensorTelemetryRow: View {
    @Environment(\.appTheme) private var theme
    let sensor: TemperatureSensor
    let isFresh: Bool
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: sensor.icon)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(theme.accent)
                .frame(width: 18)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(sensor.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text("\(sensor.origin.displayName.localized) · \(sensor.id)")
                    .font(.caption2)
                    .foregroundStyle(AppPalette.secondaryText)
                    .textSelection(.enabled)
            }

            if !isFresh {
                Text("Sin señal reciente".localized)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppPalette.warningText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.orange.opacity(0.12), in: Capsule())
            }

            Spacer(minLength: 16)

            ProgressView(value: isFresh ? min(max(sensor.temperature / 100, 0), 1) : 0)
                .tint(isFresh ? sensor.temperatureColor : .secondary)
                .frame(maxWidth: 180)
                .accessibilityHidden(true)

            Text(isFresh ? sensor.formattedTemperature : "—")
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(isFresh ? SensorVisualPolicy.temperatureTextColor(for: sensor.temperature) : AppPalette.secondaryText)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(isHovered ? theme.subtleFill : AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onHover { isHovered = $0 }
        .animation(.easeInOut(duration: 0.15), value: isHovered)
        .help("%@ · %@ · %@ · %@".localized(sensor.origin.displayName.localized, sensor.id, sensor.category.displayName, isFresh ? sensor.formattedTemperature : "Sin señal".localized))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(sensor.name), \(sensor.origin.displayName.localized), \(sensor.id): \(isFresh ? sensor.formattedTemperature : "Sin señal reciente".localized)")
    }
}

private struct CategorySensorsCardView: View {
    @Environment(\.appTheme) private var theme
    let group: DashboardView.CategorySensorGroup
    let isCollapsed: Bool
    let peakColor: Color
    let isFresh: (String) -> Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerButton

            if !isCollapsed {
                sensorList
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AppPalette.insetSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(AppPalette.separator.opacity(0.4), lineWidth: 1)
        )
    }

    private var headerButton: some View {
        Button {
            onToggle()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: group.category.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.accent)
                    .frame(width: 18)

                Text(group.category.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)

                Text((group.sensors.count == 1 ? "%d canal" : "%d canales").localized(group.sensors.count))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppPalette.secondaryText)
                    .help("Los canales de SMC e IOHID pueden referirse al mismo componente; no son un recuento de sensores físicos únicos.".localized)

                Spacer()

                if group.peakTemperature > 0 {
                    peakBadge
                }

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(AppPalette.secondaryText)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var peakBadge: some View {
        HStack(spacing: 3) {
            Text("Pico:".localized)
                .font(.caption2)
                .foregroundStyle(AppPalette.secondaryText)
            Text(String(format: "%.1f°C", group.peakTemperature))
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(peakColor)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule()
                .fill(peakColor.opacity(0.12))
        )
    }

    private var sensorList: some View {
        VStack(spacing: 2) {
            ForEach(group.sensors) { sensor in
                SensorTelemetryRow(
                    sensor: sensor,
                    isFresh: isFresh(sensor.id)
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}
