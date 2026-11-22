// SettingsView.swift
// Native macOS HIG Settings View.

import SwiftUI

private enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General"
    case intelligent = "Inteligente"
    case control = "Control"
    case diagnostics = "Diagnóstico"
    case about = "Acerca de"

    var id: Self { self }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .intelligent: "brain.head.profile"
        case .control: "fan"
        case .diagnostics: "stethoscope"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var monitor: FanMonitorService
    @ObservedObject private var langManager = LanguageManager.shared

    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @AppStorage("appThemeColor") private var appThemeColor = AppThemeColor.blue.rawValue
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    @AppStorage("showMenuBarTemp") private var showMenuBarTemp = true
    @AppStorage("showMenuBarFanSpeed") private var showMenuBarFanSpeed = false
    @AppStorage("menuBarDualDisplay") private var menuBarDualDisplay = false
    @AppStorage("menuBarDynamicColor") private var menuBarDynamicColor = true
    @AppStorage("pollingInterval") private var pollingInterval = 2.0

    @State private var showLearningInsights = false
    @State private var showAgreement = false
    @State private var showWelcomeSheet = false
    @State private var showLoginItemFailure = false
    @State private var showRemoveHelperConfirmation = false
    @State private var showCreateProfileSheet = false
    @State private var showProfileEditorSheet = false
    @AppStorage("settingsSelectedPage") private var selectedPageID = SettingsPage.general.rawValue

    private var selectedPage: SettingsPage { SettingsPage(rawValue: selectedPageID) ?? .general }

    private var selectedTheme: AppThemeColor {
        AppThemeColor.resolved(storedValue: appThemeColor)
    }

    private var appVersion: String {
        AppMetadata.version
    }

    private var appBuildNumber: String {
        AppMetadata.build
    }

    private var appBuildDate: String {
        guard let rawDate = Bundle.main.object(forInfoDictionaryKey: "VentiladorBuildDateISO") as? String else {
            return "No disponible".localized
        }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = Calendar(identifier: .gregorian)
        parser.dateFormat = "yyyy-MM-dd"

        guard let date = parser.date(from: rawDate) else { return rawDate }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: langManager.currentLanguage.localeIdentifier)
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    var body: some View {
        TabView(selection: Binding(
            get: { selectedPage },
            set: { selectedPageID = $0.rawValue }
        )) {
            generalTab
                .tabItem {
                    Label(SettingsPage.general.rawValue.localized, systemImage: SettingsPage.general.icon)
                }
                .tag(SettingsPage.general)

            intelligentTab
                .tabItem {
                    Label(SettingsPage.intelligent.rawValue.localized, systemImage: SettingsPage.intelligent.icon)
                }
                .tag(SettingsPage.intelligent)

            controlTab
                .tabItem {
                    Label(SettingsPage.control.rawValue.localized, systemImage: SettingsPage.control.icon)
                }
                .tag(SettingsPage.control)

            diagnosticsTab
                .tabItem {
                    Label(SettingsPage.diagnostics.rawValue.localized, systemImage: SettingsPage.diagnostics.icon)
                }
                .tag(SettingsPage.diagnostics)

            aboutTab
                .tabItem {
                    Label(SettingsPage.about.rawValue.localized, systemImage: SettingsPage.about.icon)
                }
                .tag(SettingsPage.about)
        }
        .frame(width: 540)
        .padding(20)
        .background(AppPalette.canvas)
        .tint(selectedTheme.accent)
        .navigationTitle(selectedPage.rawValue.localized)
        .onChange(of: pollingInterval) {
            monitor.refreshPollingInterval()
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
        .sheet(isPresented: $showAgreement) {
            UserAgreementView(
                isAlreadyAccepted: monitor.hasAcceptedCurrentAgreement,
                onAccept: { monitor.acceptCurrentAgreement() }
            )
        }
        .sheet(isPresented: $showCreateProfileSheet) {
            QuickCreateProfileSheet(monitor: monitor)
        }
        .sheet(isPresented: $showProfileEditorSheet) {
            FanProfileEditorView(monitor: monitor)
        }
        .sheet(isPresented: $showWelcomeSheet) {
            WelcomeHelloView()
        }
        .alert("Eliminar componente privilegiado".localized, isPresented: $showRemoveHelperConfirmation) {
            Button("Cancelar".localized, role: .cancel) {}
            Button("Restaurar y eliminar".localized, role: .destructive) {
                monitor.removePrivilegedHelper()
            }
        } message: {
            Text("Los ventiladores volverán a Automático y se anulará el registro del servicio XPC administrado por macOS. La app continuará funcionando en modo de solo monitoreo.".localized)
        }
        .alert("No se pudo cambiar el inicio automático".localized, isPresented: $showLoginItemFailure) {
            Button("Aceptar".localized, role: .cancel) {}
        } message: {
            Text("Comprueba la sección Ítems de inicio en Ajustes del Sistema e inténtalo de nuevo.".localized)
        }
        .onAppear {
            SettingsPreferenceMigration.apply()
            let systemEnabled = LaunchAtLoginManager.isEnabled
            if launchAtLogin != systemEnabled {
                launchAtLogin = systemEnabled
            }
            monitor.refreshBatteryHealth(force: true)
        }
    }

    private var generalTab: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        ForEach(AppThemeColor.allCases) { theme in
                            Button {
                                appThemeColor = theme.rawValue
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(theme.swatchColor)
                                        .frame(width: 24, height: 24)
                                        .shadow(color: theme.swatchColor.opacity(0.3), radius: 2, x: 0, y: 1)

                                    if appThemeColor == theme.rawValue {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 11, weight: .bold))
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black)
                                        Circle()
                                            .strokeBorder(Color.primary, lineWidth: 1.5)
                                            .frame(width: 30, height: 30)
                                    }
                                }
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(theme.displayName)
                            .accessibilityLabel(theme.displayName)
                            .accessibilityValue(appThemeColor == theme.rawValue ? "Seleccionado".localized : "")
                        }
                    }
                    .padding(.vertical, 4)

                    Picker("Color de acento".localized, selection: $appThemeColor) {
                        ForEach(AppThemeColor.allCases) { theme in
                            Text(theme.displayName).tag(theme.rawValue)
                        }
                    }
                    .accessibilityLabel("Color de acento de la aplicación".localized)
                    .help("Elige el color primario que resalta controles, gráficas e indicadores en la aplicación".localized)
                }
            } header: {
                Label("Color de acento".localized, systemImage: "paintpalette.fill")
                    .symbolRenderingMode(.hierarchical)
            }

            Section {
                Toggle("Iniciar al arrancar".localized, isOn: Binding(
                    get: { launchAtLogin },
                    set: { requested in
                        LaunchAtLoginManager.setEnabled(requested)
                        launchAtLogin = LaunchAtLoginManager.isEnabled
                        showLoginItemFailure = launchAtLogin != requested
                    }
                ))
                    .accessibilityHint("Inicia la aplicación automáticamente al iniciar sesión en macOS".localized)
                    .help("Inicia Ventilador automáticamente al iniciar sesión en macOS".localized)
                LabeledContent("Seguridad al salir".localized) {
                    Label("Siempre restaura Automático".localized, systemImage: "checkmark.shield.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(AppPalette.secondaryText)
                }

                DisclosureGroup("Detección del equipo (avanzado)".localized) {
                    Picker("Tipo de equipo".localized, selection: $monitor.equipmentTypeOverride) {
                        Text("Detectar automáticamente (recomendado)".localized).tag("auto")
                        Text("Comprobar ventiladores disponibles".localized).tag("withFans")
                        Text("Solo monitoreo".localized).tag("fanless")
                    }
                    Text("Deja la detección automática para el uso diario. Solo monitoreo desactiva las órdenes de ventilación; comprobar ventiladores no crea capacidades que el equipo no tenga.".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }

                Picker("Idioma".localized, selection: $langManager.selectedLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .accessibilityLabel("Idioma de la aplicación".localized)
                .help("Cambia el idioma de la aplicación".localized)
            } header: {
                Label("General".localized, systemImage: "gearshape.fill")
                    .symbolRenderingMode(.hierarchical)
            }

            Section {
                Toggle(isOn: $showMenuBarIcon) {
                    HStack(spacing: 8) {
                        MenuBarLogoView()
                            .accessibilityHidden(true)
                        Text("Mostrar icono en barra de menús".localized)
                    }
                }
                    .onChange(of: showMenuBarIcon) { _, _ in
                        monitor.notifyMenuBarPreferenceChanged()
                    }
                    .accessibilityHint("Muestra u oculta el icono gráfico en la barra de menús".localized)
                    .help("Muestra u oculta el icono de la aplicación en la barra superior".localized)

                Toggle("Mostrar temperatura".localized, isOn: $showMenuBarTemp)
                    .onChange(of: showMenuBarTemp) { _, _ in
                        menuBarDualDisplay = false
                        monitor.notifyMenuBarPreferenceChanged()
                    }
                    .accessibilityHint("Muestra o esconde la temperatura en grados en la barra superior".localized)
                    .help("Muestra la temperatura en grados Celsius junto al icono en la barra de menús".localized)

                Toggle("Mostrar RPM".localized, isOn: $showMenuBarFanSpeed)
                    .onChange(of: showMenuBarFanSpeed) { _, _ in
                        menuBarDualDisplay = false
                        monitor.notifyMenuBarPreferenceChanged()
                    }
                    .accessibilityHint("Muestra o esconde la velocidad en RPM en la barra superior".localized)
                    .help("Muestra la velocidad actual de los ventiladores en la barra de menús".localized)

                Text("Activa Temperatura y RPM para ver ambos valores juntos. Puedes ocultarlos por separado.".localized)
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)

                Toggle("Color dinámico térmico".localized, isOn: $menuBarDynamicColor)
                    .onChange(of: menuBarDynamicColor) { _, _ in
                        monitor.notifyMenuBarPreferenceChanged()
                    }
                    .accessibilityHint("Colorea el indicador de la barra de menús según la temperatura (<55°C verde, 55-74°C naranja, ≥75°C rojo)".localized)
                    .help("Colorea el texto de la barra de menús en verde (<55°C), naranja (55-74°C) o rojo (≥75°C) según el calor real".localized)

                if menuBarDynamicColor {
                    HStack(spacing: 12) {
                        HStack(spacing: 4) {
                            Circle().fill(AppPalette.successText).frame(width: 8, height: 8)
                            Text("< 55 °C Fresco".localized).font(.caption2)
                        }
                        HStack(spacing: 4) {
                            Circle().fill(AppPalette.warningText).frame(width: 8, height: 8)
                            Text("55–74 °C Normal".localized).font(.caption2)
                        }
                        HStack(spacing: 4) {
                            Circle().fill(AppPalette.dangerText).frame(width: 8, height: 8)
                            Text("≥ 75 °C Alta".localized).font(.caption2)
                        }
                    }
                    .foregroundStyle(AppPalette.secondaryText)
                    .padding(.vertical, 2)
                }

                Picker("Sensor a vigilar".localized, selection: $monitor.selectedMenuBarSensorId) {
                    Text("\("CPU · pico".localized) · \("Calculado".localized)").tag("")
                    ForEach(monitor.sensors) { sensor in
                        Text("\(sensor.name) · \(sensor.origin.displayName.localized)")
                            .tag(sensor.id)
                            .help(sensor.id)
                    }
                }
                .accessibilityLabel("Sensor térmico de la barra de menús".localized)
                .help("Selecciona qué sensor térmico representa la temperatura en la barra de menús".localized)
            } header: {
                Label("Barra de Menú".localized, systemImage: "menubar.rectangle")
                    .symbolRenderingMode(.hierarchical)
            }
        }
        .formStyle(.grouped)
    }

    private var intelligentTab: some View {
        Form {
            Section {
                Text("En Inteligente, Ventilador ajusta las RPM según las temperaturas y la carga observada. En Automático, el control queda en macOS.".localized)
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(selectedTheme.accent)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Privacidad del motor local".localized)
                            .font(.subheadline.weight(.semibold))
                        Text("El motor de IA local únicamente analiza métricas agregadas de uso de CPU, RAM y calor de los procesos para anticipar la refrigeración. Nunca inspecciona documentos, ventanas, pulsaciones ni historial.".localized)
                            .font(.caption)
                            .foregroundStyle(AppPalette.secondaryText)
                    }
                }
                .padding(10)
                .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 8))

                Toggle("Aprendizaje local".localized, isOn: Binding(
                    get: { monitor.learningEngine.isEnabled },
                    set: {
                        monitor.objectWillChange.send()
                        monitor.learningEngine.isEnabled = $0
                    }
                ))
                .help("Guarda observaciones térmicas para ajustar futuras predicciones. Pausarlo conserva el aprendizaje guardado.".localized)

                Toggle("Detectar aplicaciones exigentes".localized, isOn: Binding(
                    get: { monitor.processMonitor.isEnabled },
                    set: {
                        monitor.objectWillChange.send()
                        monitor.processMonitor.isEnabled = $0
                    }
                ))
                .accessibilityHint("Monitorea aplicaciones para activar enfriamiento preventivo antes de que suba la temperatura".localized)
                .help("Detecta procesos con alta carga usando CPU y memoria para anticipar calor".localized)

                if monitor.processMonitor.isEnabled {
                    let apps = monitor.processMonitor.watchedApps
                    if apps.isEmpty {
                        Text("No hay apps vigiladas.".localized)
                            .foregroundStyle(AppPalette.secondaryText)
                            .font(.caption)
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("%d apps, juegos y emuladores vigilados".localized(apps.count))
                                .foregroundStyle(AppPalette.secondaryText)
                                .font(.caption.weight(.medium))
                            Text("Incluye: CrossOver, Whisky, Ryujinx, RPCS3, Dolphin, Steam, Blender, Final Cut...".localized)
                                .foregroundStyle(AppPalette.secondaryText)
                                .font(.caption2)
                        }
                        if !monitor.processMonitor.allActiveBundleIDs.isEmpty {
                            let activeNames = monitor.processMonitor.allActiveBundleIDs.compactMap {
                                monitor.processMonitor.activeAppNames[$0]
                            }
                            Label(
                                "Carga activa: %@".localized(activeNames.joined(separator: ", ")),
                                systemImage: "flame.fill"
                            )
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(selectedTheme.accent)
                            .font(.caption.weight(.semibold))
                        }
                    }
                }

                Button("Ver cómo aprende el motor inteligente".localized) {
                    showLearningInsights = true
                }
                .buttonStyle(.link)
                .help("Abre el panel de aprendizaje local y métricas estadísticas (⌘5)".localized)
                .padding(.top, 4)

            } header: {
                Label("Funciones Inteligentes".localized, systemImage: "brain.head.profile")
                    .symbolRenderingMode(.hierarchical)
            }

            Section {
                Toggle("Cambio de perfil por fuente de energía".localized, isOn: Binding(
                    get: { monitor.profileStore.autoPowerSwitchEnabled },
                    set: { newValue in
                        monitor.profileStore.autoPowerSwitchEnabled = newValue
                        monitor.evaluateAutoPowerSwitch()
                    }
                ))
                .accessibilityHint("Aplica automáticamente perfiles distintos según si el Mac está conectado al cargador o funciona con batería".localized)
                .help("Aplica el perfil asignado al cambiar entre batería y cargador".localized)

                if monitor.profileStore.autoPowerSwitchEnabled {
                    Picker("Conectado a corriente".localized, selection: Binding(
                        get: { monitor.profileStore.acProfileID ?? FanControlProfile.unifiedIntelligent.id },
                        set: {
                            monitor.profileStore.acProfileID = $0
                            if monitor.profileStore.autoPowerSwitchEnabled && !monitor.powerState.isOnBattery {
                                monitor.evaluateAutoPowerSwitch()
                            }
                        }
                    )) {
                        ForEach(monitor.profileStore.profiles) { profile in
                            Text(profile.name.localized).tag(profile.id)
                        }
                    }
                    .accessibilityLabel("Perfil al conectar a corriente".localized)
                    .help("Perfil térmico que se activará automáticamente al conectar el cargador".localized)

                    Picker("En batería".localized, selection: Binding(
                        get: { monitor.profileStore.batteryProfileID ?? FanControlProfile.unifiedIntelligent.id },
                        set: {
                            monitor.profileStore.batteryProfileID = $0
                            if monitor.profileStore.autoPowerSwitchEnabled && monitor.powerState.isOnBattery {
                                monitor.evaluateAutoPowerSwitch()
                            }
                        }
                    )) {
                        ForEach(monitor.profileStore.profiles) { profile in
                            Text(profile.name.localized).tag(profile.id)
                        }
                    }
                    .accessibilityLabel("Perfil en batería".localized)
                    .help("Perfil térmico que se activará automáticamente al usar la batería".localized)

                    Text("Con Inteligente o Manual activos y el control autorizado, cambia al perfil asignado al conectar o desconectar el cargador. Automático permanece bajo control de macOS.".localized)
                        .foregroundStyle(AppPalette.secondaryText)
                        .font(.caption)
                }
            } header: {
                Label("Cambio de Perfil por Alimentación".localized, systemImage: "bolt.badge.automatic")
                    .symbolRenderingMode(.hierarchical)
            }

            Section {
                Picker("Perfil activo".localized, selection: Binding(
                    get: { monitor.profileStore.selectedProfileID },
                    set: { profileID in
                        guard let profileID,
                              let profile = monitor.profileStore.profiles.first(where: {
                                  $0.id == profileID
                              }) else {
                            return
                        }
                        HapticFeedback.performAlignment()
                        monitor.activateProfile(profile)
                    }
                )) {
                    Section("Inteligente".localized) {
                        ForEach(monitor.profileStore.adaptiveProfiles) { profile in
                            Text(profile.name.localized).tag(profile.id as UUID?)
                        }
                    }
                    Section("Manual".localized) {
                        ForEach(monitor.profileStore.fixedSpeedProfiles) { profile in
                            Text(profile.name.localized).tag(profile.id as UUID?)
                        }
                    }
                }
                .accessibilityLabel("Perfil activo".localized)
                .help("Selecciona el perfil térmico activo o define uno personalizado".localized)
                .disabled(!monitor.canControlFans || monitor.isFanTestRunning || !monitor.pendingFanControls.isEmpty)

                if !monitor.canControlFans {
                    Text(profileAvailabilityExplanation)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }

                HStack {
                    Button {
                        showCreateProfileSheet = true
                    } label: {
                        Label("Crear nuevo perfil...".localized, systemImage: "plus.circle")
                    }
                    .accessibilityHint("Abre el asistente para crear un perfil personalizado".localized)
                    .help("Crea un nuevo perfil con velocidad constante personalizada o curva de 2 puntos (⌘N)".localized)

                    Spacer()

                    Button {
                        showProfileEditorSheet = true
                    } label: {
                        Label("Gestionar perfiles...".localized, systemImage: "slider.horizontal.3")
                    }
                    .accessibilityHint("Abre el editor completo de curvas y perfiles térmicos".localized)
                    .help("Edita curvas personalizadas, puntos y perfiles existentes".localized)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Ruido y refrigeración en Inteligente".localized)
                        .font(.subheadline.weight(.medium))

                    HStack {
                        Label("Silencioso".localized, systemImage: "speaker.wave.1.fill")
                            .font(.caption)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(AppPalette.secondaryText)
                        Spacer()
                        Label("Mayor refrigeración".localized, systemImage: "snowflake")
                            .font(.caption)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(AppPalette.secondaryText)
                    }

                    Slider(value: $monitor.coolingPreference, in: 0...1)
                        .tint(selectedTheme.accent)
                        .accessibilityLabel("Ruido y refrigeración en Inteligente".localized)
                        .accessibilityValue(monitor.coolingPreference < 0.35 ? "Silencioso".localized : (monitor.coolingPreference > 0.65 ? "Mayor refrigeración".localized : "Equilibrado".localized))
                        .accessibilityHint("Desplaza hacia Silencioso para menor ruido o hacia Mayor refrigeración para mayor refrigeración".localized)
                        .help("Ajusta el equilibrio entre silencio acústico y enfriamiento preventivo".localized)

                    Text("Esta preferencia se aplica en Inteligente. Hacia Silencioso reduce la anticipación; hacia Mayor refrigeración aumenta la respuesta preventiva. Las protecciones térmicas siempre tienen prioridad.".localized)
                        .font(.caption2)
                        .foregroundStyle(AppPalette.secondaryText)
                }
                .padding(.vertical, 4)

                if let decision = monitor.activeDecision {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(decision.summary, systemImage: "brain.head.profile")
                            .font(.subheadline.weight(.semibold))
                            .symbolRenderingMode(.hierarchical)
                        Text(decision.factors.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(AppPalette.secondaryText)
                    }
                }

                ThermalAlertsSettings.content(service: monitor.alertService)
            } header: {
                Label("Modo Inteligente y perfiles".localized, systemImage: "fan.fill")
                    .symbolRenderingMode(.hierarchical)
            }
        }
        .formStyle(.grouped)
    }

    private var controlTab: some View {
        Form {
            Section {
                Slider(value: Binding(
                    get: { SettingsPreferenceMigration.normalizedPollingInterval(pollingInterval) },
                    set: { pollingInterval = $0 }
                ), in: PollingPolicy.allowedForegroundInterval, step: 0.5) {
                    Text("Actualización con el panel abierto".localized)
                }
                .accessibilityLabel("Intervalo de lectura SMC".localized)
                .accessibilityValue("%@ segundos".localized(String(format: "%.1f", pollingInterval)))
                .accessibilityHint("Ajusta la frecuencia de actualización del monitoreo térmico".localized)
                .help("Define la frecuencia preferida cuando el panel o el menú están abiertos".localized)

                Text("Frecuencia: %@ segundos".localized(String(format: "%.1f", pollingInterval)))
                    .foregroundStyle(AppPalette.secondaryText)
                    .font(.caption)
                Text("Con el panel cerrado, la app reduce automáticamente la frecuencia para ahorrar recursos. Las comprobaciones de seguridad mantienen su propio ritmo.".localized)
                    .foregroundStyle(AppPalette.secondaryText)
                    .font(.caption)
            } header: {
                Label("Frecuencia de actualización".localized, systemImage: "gauge.with.needle")
                    .symbolRenderingMode(.hierarchical)
            }

            Section {
                LabeledContent("Estado".localized) {
                    Label(
                        controlAuthorizationLabel.localized,
                        systemImage: monitor.canControlFans ? "checkmark.shield.fill" : "lock.shield.fill"
                    )
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(monitor.canControlFans ? AppPalette.successText : AppPalette.warningText)
                    .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel("Estado de control de ventiladores".localized)
                .accessibilityValue(controlAuthorizationLabel.localized)

                if monitor.fans.isEmpty || monitor.hasUnavailableFanLimits {
                    Text(monitor.fanAvailabilityDescription.localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }

                if !monitor.hasAcceptedCurrentAgreement {
                    Text("El control activo permanece bloqueado hasta aceptar el acuerdo. El monitoreo térmico continúa disponible.".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)

                    Button("Revisar y aceptar acuerdo".localized) {
                        showAgreement = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(selectedTheme.accentFill)
                    .foregroundStyle(.white)
                    .accessibilityHint("Abre los términos de servicio y responsabilidad para habilitar el control manual".localized)
                    .help("Abre el acuerdo de usuario para habilitar el control manual de ventiladores".localized)
                } else if !monitor.helperAvailable && !monitor.fans.isEmpty && !monitor.hasUnavailableFanLimits {
                    Text("La autorización permite cambiar las RPM. El monitoreo de temperaturas funciona sin ella.".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)

                    Button {
                        monitor.installPrivilegedHelper()
                    } label: {
                        if monitor.isInstallingHelper {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Autorizar control".localized, systemImage: "lock.open.fill")
                                .symbolRenderingMode(.hierarchical)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(selectedTheme.accentFill)
                    .foregroundStyle(.white)
                    .disabled(monitor.isInstallingHelper)
                    .accessibilityHint("Solicita autorización del sistema para instalar el asistente privilegiado de control SMC".localized)
                    .help("Instala el componente privilegiado con autorización de macOS para cambiar RPM".localized)
                } else if monitor.helperAvailable && !monitor.canControlFans {
                    Text("El componente de control está instalado. El control activo requiere una conexión, límites de RPM y lecturas térmicas válidos.".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }

                if monitor.helperAvailable {
                    Button("Eliminar componente de control".localized, role: .destructive) {
                        showRemoveHelperConfirmation = true
                    }
                    .disabled(monitor.isRemovingHelper)
                    .accessibilityHint("Desinstala el componente y restaura el control de ventiladores a macOS".localized)
                    .help("Desinstala el helper privilegiado y devuelve los ventiladores al control automático de macOS".localized)
                }
            } header: {
                Label("Control de Ventiladores".localized, systemImage: "fan.fill")
                    .symbolRenderingMode(.hierarchical)
            }
        }
        .formStyle(.grouped)
    }

    private var diagnosticsTab: some View {
        Form {
            Section {
                if monitor.fans.isEmpty {
                    Text("No se detectaron ventiladores mecánicos (equipo con refrigeración pasiva).".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                } else {
                    Text("Solicita un aumento temporal de RPM y observa lecturas recientes durante un máximo de 12 segundos por ventilador. Al terminar devuelve el control a macOS. No mide desgaste, fricción ni vida útil y no sustituye Diagnóstico Apple.".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)

                    if monitor.isFanTestRunning {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                ProgressView(value: monitor.fanTestProgress, total: 1.0)
                                Text("\(Int(monitor.fanTestProgress * 100))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(AppPalette.secondaryText)
                            }
                            Text(monitor.fanTestStatusMessage)
                                .font(.caption)
                                .foregroundStyle(selectedTheme.accent)

                            Button("Cancelar Auto Test".localized, role: .destructive) {
                                monitor.cancelFanTest()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Interrumpe la observación y espera la devolución del control a macOS".localized)
                        }
                        .padding(.vertical, 4)
                    } else {
                        HStack {
                            Button {
                                monitor.startFanTest()
                            } label: {
                                Label("Iniciar Auto Test de ventiladores".localized, systemImage: "play.circle.fill")
                                    .symbolRenderingMode(.hierarchical)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(selectedTheme.accentFill)
                            .foregroundStyle(.white)
                            .disabled(!monitor.canControlFans)
                            .help("Observa la respuesta de RPM sin diagnosticar el estado mecánico".localized)

                            if !monitor.canControlFans {
                                Text("Requiere autorización SMC".localized)
                                    .font(.caption)
                                    .foregroundStyle(AppPalette.warningText)
                            }
                        }
                    }

                    if !monitor.isFanTestRunning && !monitor.fanTestStatusMessage.isEmpty {
                        Text(monitor.fanTestStatusMessage)
                            .font(.caption)
                            .foregroundStyle(AppPalette.secondaryText)
                    }

                    if !monitor.fanTestResults.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Divider()
                            Text("Resultados del diagnóstico:".localized)
                                .font(.caption.weight(.semibold))

                            ForEach(monitor.fanTestResults) { result in
                                HStack(spacing: 8) {
                                    Image(systemName: result.isSimulated || result.outcome == .rotationObserved
                                          ? "info.circle.fill"
                                          : (result.tachometerWorking ? "checkmark.circle.fill" : "questionmark.circle.fill"))
                                        .symbolRenderingMode(.hierarchical)
                                        .foregroundStyle(result.tachometerWorking ? AppPalette.successText : AppPalette.warningText)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(result.name)
                                            .font(.subheadline.weight(.medium))
                                        Text("Inicial: %d RPM · Pico: %d RPM · Objetivo: %d RPM".localized(result.baselineRPM, result.peakRPM, result.targetRPM))
                                            .font(.caption2)
                                            .foregroundStyle(AppPalette.secondaryText)
                                        Text(result.statusMessage)
                                            .font(.caption2)
                                            .foregroundStyle(result.tachometerWorking ? AppPalette.secondaryText : AppPalette.warningText)
                                        Text("%d lecturas válidas · %.1f s".localized(result.sampleCount, result.measurementDuration))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(AppPalette.secondaryText)
                                    }
                                    Spacer()
                                }
                                .padding(6)
                                .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                }
            } header: {
                Label("Auto Test de Ventiladores".localized, systemImage: "fan.fill")
                    .symbolRenderingMode(.hierarchical)
            }

            Section {
                let battery = monitor.batteryHealth
                if battery.isAvailable {
                    if let health = battery.healthPercentage {
                        LabeledContent((battery.healthSource == .macOS ? "Capacidad máxima" : "Capacidad estimada").localized) {
                            Text(String(format: "%.1f %%", health))
                                .fontWeight(.semibold)
                                .foregroundStyle(health >= 80 ? AppPalette.successText : AppPalette.warningText)
                        }
                        Text(battery.healthSourceDescription.localized)
                            .font(.caption)
                            .foregroundStyle(AppPalette.secondaryText)
                    }
                    if let cycles = battery.cycleCount {
                        LabeledContent("Ciclos de carga".localized) {
                            if let maxCycles = battery.designCycleCount {
                                Text("%d / %d ciclos".localized(cycles, maxCycles))
                                    .foregroundStyle(cycles > maxCycles ? AppPalette.warningText : AppPalette.secondaryText)
                            } else {
                                Text(cycles, format: .number)
                                    .foregroundStyle(AppPalette.secondaryText)
                            }
                        }
                    }
                    if let rawMax = battery.rawMaxCapacity, let design = battery.designCapacity {
                        LabeledContent("Capacidad de carga medida".localized) {
                            Text("%d mAh / %d mAh".localized(rawMax, design))
                                .foregroundStyle(AppPalette.secondaryText)
                        }
                    }
                    if let temp = battery.temperature {
                        LabeledContent("Temperatura de batería".localized) {
                            Text(String(format: "%.1f °C", temp))
                                .foregroundStyle(temp >= 45 ? AppPalette.warningText : AppPalette.secondaryText)
                        }
                    }
                } else {
                    Text("No hay datos de batería disponibles.".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }
            } header: {
                Label("Salud de la Batería".localized, systemImage: "battery.100.bolt")
                    .symbolRenderingMode(.hierarchical)
            }

            Section {
                Button {
                    monitor.exportHistoryCSV()
                } label: {
                    Label("Exportar historial térmico (CSV)".localized, systemImage: "arrow.up.doc")
                        .symbolRenderingMode(.hierarchical)
                }
                .help("Exporta todos los datos térmicos registrados a un archivo CSV en disco".localized)

                if let message = monitor.historyExportMessage {
                    Text(message.localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }

                Button("Generar paquete de soporte".localized) {
                    monitor.generateSupportPackage()
                }
                .accessibilityHint("Crea un archivo ZIP con registros del sistema para diagnóstico".localized)
                .help("Crea un archivo de diagnóstico con registros del sistema para soporte técnico".localized)

                if let message = monitor.supportPackageMessage {
                    Text(message.localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }

                if FileManager.default.fileExists(atPath: "/Applications/IORegistryExplorer.app") {
                    Button {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/IORegistryExplorer.app"))
                    } label: {
                        Label("Examinar IOKit y SMC con IORegistryExplorer".localized, systemImage: "cpu")
                            .symbolRenderingMode(.hierarchical)
                    }
                    .help("Abre la herramienta de hardware de Apple para auditar registros del sistema y sensores".localized)
                }
            } header: {
                Label("Exportación y Registros".localized, systemImage: "square.and.arrow.up")
                    .symbolRenderingMode(.hierarchical)
            }

            Section {
                LabeledContent("Compatibilidad".localized) {
                    Label(
                        (monitor.compatibility.isSupportedOS && monitor.compatibility.isSupportedArchitecture
                            ? "Compatible"
                            : "Compatibilidad limitada").localized,
                        systemImage: monitor.compatibility.isSupportedOS && monitor.compatibility.isSupportedArchitecture
                            ? "checkmark.seal.fill"
                            : "exclamationmark.triangle.fill"
                    )
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(
                        monitor.compatibility.isSupportedOS && monitor.compatibility.isSupportedArchitecture
                            ? AppPalette.successText
                            : AppPalette.warningText
                    )
                    .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel("Compatibilidad del sistema".localized)
                .accessibilityValue((monitor.compatibility.isSupportedOS && monitor.compatibility.isSupportedArchitecture ? "Compatible" : "Compatibilidad limitada").localized)

                LabeledContent("Equipo".localized, value: monitor.compatibility.modelIdentifier)
                LabeledContent("Chip".localized, value: monitor.compatibility.chipDisplayName)
                LabeledContent("Sistema".localized, value: monitor.compatibility.osVersion)

                Divider()

                LabeledContent("Aprendizaje local".localized) {
                    Label(
                        monitor.learningEngine.persistenceIssue == nil ? "Protegido".localized : "Revisar".localized,
                        systemImage: monitor.learningEngine.persistenceIssue == nil
                            ? "checkmark.shield.fill"
                            : "exclamationmark.triangle.fill"
                    )
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(monitor.learningEngine.persistenceIssue == nil ? AppPalette.successText : AppPalette.warningText)
                    .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel("Estado de persistencia del aprendizaje local".localized)
                .accessibilityValue(monitor.learningEngine.persistenceIssue == nil ? "Protegido".localized : "Revisar".localized)

                if let savedAt = monitor.learningEngine.lastSavedAt {
                    LabeledContent(
                        "Último guardado".localized,
                        value: savedAt.formatted(date: .abbreviated, time: .shortened)
                    )
                }
                LabeledContent("Copia de seguridad".localized) {
                    Text(monitor.learningEngine.hasLearningBackup ? "Disponible".localized : "Pendiente".localized)
                        .foregroundStyle(AppPalette.secondaryText)
                }
                if let issue = monitor.learningEngine.persistenceIssue {
                    Text(issue.localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.warningText)
                }
            } header: {
                Label("Compatibilidad y Hardware".localized, systemImage: "stethoscope")
                    .symbolRenderingMode(.hierarchical)
            }
        }
        .formStyle(.grouped)
    }

    private var aboutTab: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    AppBrandIconView(size: 44)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ventilador macOS".localized)
                            .font(.headline)
                        Text("Versión %@ • Apple Silicon Native".localized(appVersion))
                            .font(.subheadline)
                            .foregroundStyle(AppPalette.secondaryText)
                        Text("Compilada el %@ · build %@".localized(appBuildDate, appBuildNumber))
                            .font(.caption)
                            .foregroundStyle(AppPalette.secondaryText)
                        Text("Creada por Diego Verdezoto · Team STAT".localized)
                            .font(.caption)
                            .foregroundStyle(AppPalette.secondaryText)
                    }
                }
                .padding(.vertical, 8)

                Button {
                    showWelcomeSheet = true
                } label: {
                    Label("Recorrido de bienvenida".localized, systemImage: "sparkles")
                }
                .buttonStyle(.bordered)
                .help("Repasa los modos de ventilación y las funciones principales paso a paso".localized)

                Button("Acuerdo de usuario y privacidad".localized) {
                    showAgreement = true
                }
                .buttonStyle(.link)
                .help("Consulta los términos de uso, descargo de responsabilidad y privacidad local".localized)

                SignedUpdateSettings(service: monitor.updateService)
            } header: {
                Label("Acerca de".localized, systemImage: "info.circle.fill")
                    .symbolRenderingMode(.hierarchical)
            }
        }
        .formStyle(.grouped)
    }

    private var controlAuthorizationLabel: String {
        if monitor.fans.isEmpty || monitor.hasUnavailableFanLimits { return "Solo lectura" }
        if !monitor.hasAcceptedCurrentAgreement { return "Acuerdo pendiente" }
        return monitor.canControlFans ? "Autorizado" : "Solo lectura"
    }

    private var profileAvailabilityExplanation: String {
        if monitor.fans.isEmpty || monitor.hasUnavailableFanLimits {
            return monitor.fanAvailabilityDescription.localized
        }
        if !monitor.hasAcceptedCurrentAgreement || !monitor.helperAvailable {
            return "Para activar un perfil, autoriza el control en la pestaña Control.".localized
        }
        return "El control activo no está disponible en este momento. Revisa su estado en la pestaña Control.".localized
    }
}
