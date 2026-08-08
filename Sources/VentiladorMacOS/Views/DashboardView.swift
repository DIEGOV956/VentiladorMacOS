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
    case silent = "Silencioso"
    case smart = "Inteligente"
    case performance = "Rendimiento"
    case maximum = "Máximo"

    var id: Self { self }

    var icon: String {
        switch self {
        case .automatic: "arrow.triangle.2.circlepath"
        case .silent: "speaker.slash"
        case .smart: "sparkles"
        case .performance: "flame"
        case .maximum: "wind"
        }
    }

    var color: Color {
        switch self {
        case .automatic: .blue
        case .silent: .cyan
        case .smart: .purple
        case .performance: .orange
        case .maximum: .red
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

    var body: some View {
        ZStack {
            DeckAmbientBackground()

            HSplitView {
                controlDeck
                    .frame(minWidth: 330, idealWidth: 370, maxWidth: 430)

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
                .padding(.horizontal, 18)
                .padding(.top, 34)
                .padding(.bottom, 14)

            ScrollView {
                VStack(spacing: 14) {
                    thermalHeadroomCard
                    ThermalContributorCard(monitor: monitor.processMonitor)

                    if !monitor.canControlFans || monitor.isWriteRestricted {
                        controlAccessCard
                    }

                    if monitor.fans.isEmpty {
                        fanlessCard
                    } else {
                        GlassEffectContainer(spacing: 14) {
                            VStack(spacing: 14) {
                                ForEach(monitor.fans) { fan in
                                    FanCardView(
                                        fan: fan,
                                        canControl: monitor.canControlFans,
                                        isApplying: monitor.pendingFanControls.contains(fan.id),
                                        onModeChanged: { monitor.setFanMode(fan.id, mode: $0) },
                                        onTargetRPMChanged: { monitor.setFanTargetRPM(fan.id, rpm: $0) }
                                    )
                                }
                            }
                        }
                    }

                    quickProfiles
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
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

    private var thermalHeadroomCard: some View {
        let fraction = ThermalHeadroom.fraction(for: monitor.compositeTemperature)
        return VStack(alignment: .leading, spacing: 9) {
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
        .padding(14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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

    private var quickProfiles: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Perfiles rápidos".localized)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            GlassEffectContainer(spacing: 6) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                    ForEach(DeckPreset.allCases) { preset in
                        let active = isPresetActive(preset)
                        Button {
                            applyPreset(preset)
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: preset.icon)
                                    .font(.system(size: 13, weight: .semibold))
                                Text(preset.rawValue.localized)
                                    .font(.system(size: 9, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.70)
                            }
                            .foregroundStyle(active ? preset.color : .secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.glass(.regular.tint(active ? preset.color.opacity(0.2) : nil)))
                        .help(preset.rawValue.localized)
                        .accessibilityLabel("Perfil %@".localized(preset.rawValue.localized))
                    }
                }
            }
        }
        .disabled(!monitor.canControlFans || !monitor.pendingFanControls.isEmpty)
    }

    private var fanlessCard: some View {
        ContentUnavailableView(
            "Refrigeración pasiva".localized,
            systemImage: "wind.slash",
            description: Text("Este Mac no expone ventiladores controlables; el monitoreo térmico continúa activo.".localized)
        )
        .frame(maxWidth: .infinity, minHeight: 170)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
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
        HStack(spacing: 12) {
            // Tab Selector
            Picker("Vista".localized, selection: $selectedTab) {
                ForEach(DeckTab.allCases) { tab in
                    Label(tab.rawValue.localized, systemImage: tab.icon)
                        .tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 340)

            Spacer()

            // Status Badge, Profile Selector & Settings Icon
            HStack(spacing: 8) {
                // SMC Status
                HStack(spacing: 5) {
                    Circle()
                        .fill(monitor.isConnected ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                        .shadow(color: (monitor.isConnected ? Color.green : Color.orange).opacity(0.6), radius: 3)
                    Text(monitor.isConnected ? "SMC Conectado".localized : "Solo lectura".localized)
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
        .frame(height: 32)
    }

    private var statusGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ThermalSummaryGlassCard(
                category: .cpu,
                value: averageTemperature(for: .cpu)
            )
            ThermalSummaryGlassCard(
                category: .gpu,
                value: averageTemperature(for: .gpu)
            )
            ThermalSummaryGlassCard(
                category: .ssd,
                value: averageTemperature(for: .ssd)
            )
            ThermalSummaryGlassCard(
                category: .battery,
                value: averageTemperature(for: .battery)
            )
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

            Picker("Categoría".localized, selection: $selectedSensorCategory) {
                Text("Todos".localized).tag(nil as SensorCategory?)
                ForEach(SensorCategory.allCases, id: \.self) { category in
                    Text(category.displayName).tag(category as SensorCategory?)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 130)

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
                        Text("Últimos dos minutos de los sensores principales".localized)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label("Pico %d°C".localized(maxTemperature.safeInt), systemImage: "flame.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(maxTemperature > 80 ? .red : .orange)
                }

                Chart(chartHistory) { point in
                    LineMark(
                        x: .value("Hora", point.timestamp),
                        y: .value("Temperatura", point.temperature)
                    )
                    .foregroundStyle(by: .value("Sensor", sensorName(for: point.sensorId)))
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2))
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

                Divider()

                ThermalForecastWidget(
                    forecast: monitor.forecast,
                    currentTemp: monitor.compositeTemperature,
                    history: monitor.compositeTempHistory.map { ($0.timestamp, $0.temperature) }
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
                    Text(monitor.isConnected ? "SMC Conectado".localized : "Solo lectura".localized)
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
        let preferred = Set(["Tp0T", "Tg0f", "TH0A", "TB0T"])
        let filtered = monitor.temperatureHistory.filter { preferred.contains($0.sensorId) }
        return filtered.isEmpty ? monitor.temperatureHistory : filtered
    }

    private var maxTemperature: Double {
        monitor.sensors.map(\.temperature).max() ?? 0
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

    private func averageTemperature(for category: SensorCategory) -> Double? {
        let values = monitor.sensors.filter { $0.category == category }.map(\.temperature)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    private func sensorName(for id: String) -> String {
        monitor.sensors.first(where: { $0.id == id })?.name ?? id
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
            return monitor.fans.allSatisfy { $0.mode == .smart } &&
                profile.fixedSpeedRPM == nil &&
                !["Silencioso", "Rendimiento"].contains(profile.name)
        case .silent:
            return monitor.fans.allSatisfy { $0.mode == .smart } &&
                monitor.profileStore.selectedProfile?.name == "Silencioso"
        case .performance:
            return monitor.fans.allSatisfy { $0.mode == .smart } &&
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
        .padding(14)
        .glassEffect(
            .regular.tint(accentColor.opacity(monitor.heavyProcessDetected ? 0.12 : 0.05)),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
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
                Text("—")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.secondary)
            }

            Text(category.displayName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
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
                .contentTransition(.numericText(value: sensor.temperature))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
