// SettingsView.swift
// Native macOS HIG Settings View.

import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var monitor: FanMonitorService
    @ObservedObject private var langManager = LanguageManager.shared

    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @AppStorage("showMenuBarTemp") private var showMenuBarTemp = true
    @AppStorage("showMenuBarFanSpeed") private var showMenuBarFanSpeed = false
    @AppStorage("pollingInterval") private var pollingInterval = 2.0

    @State private var showLearningInsights = false
    @State private var showAgreement = false
    @State private var showRemoveHelperConfirmation = false
    @State private var showProfileEditor = false
    @State private var showCreateProfileSheet = false

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Desarrollo"
    }

    var body: some View {
        Form {
            Section {
                Toggle("Iniciar al arrancar".localized, isOn: $launchAtLogin)
                LabeledContent("Seguridad al salir".localized) {
                    Label("Siempre restaura Automático".localized, systemImage: "checkmark.shield.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.green)
                }

                Picker("Tipo de Equipo".localized, selection: $monitor.equipmentTypeOverride) {
                    Text("Detección Automática".localized).tag("auto")
                    Text("Forzar: Con Ventilador".localized).tag("withFans")
                    Text("Forzar: Sin Ventilador (Solo Monitoreo)".localized).tag("fanless")
                }

                Picker("Idioma".localized, selection: $langManager.selectedLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
            } header: {
                Label("General".localized, systemImage: "gearshape.fill")
                    .symbolRenderingMode(.hierarchical)
            }

            Section {
                Toggle("Detección de Apps Pesadas (App-Aware)".localized, isOn: Binding(
                    get: { monitor.processMonitor.isEnabled },
                    set: { monitor.processMonitor.isEnabled = $0 }
                ))

                if monitor.processMonitor.isEnabled {
                    let apps = monitor.processMonitor.watchedApps
                    if apps.isEmpty {
                        Text("No hay apps vigiladas.".localized)
                            .foregroundStyle(.secondary)
                            .font(.caption)
                    } else {
                        let appNames = apps.prefix(4).map(\.name).joined(separator: ", ")
                        VStack(alignment: .leading, spacing: 3) {
                            Text("%d apps vigiladas".localized(apps.count))
                                .foregroundStyle(.secondary)
                                .font(.caption.weight(.medium))
                            Text("Incluye: %@".localized(appNames))
                                .foregroundStyle(.tertiary)
                                .font(.caption)
                        }
                        if !monitor.processMonitor.allActiveBundleIDs.isEmpty {
                            let activeNames = monitor.processMonitor.allActiveBundleIDs.compactMap {
                                monitor.processMonitor.activeAppNames[$0]
                            }
                            Label(
                                "Carga activa: %@".localized(activeNames.joined(separator: ", ")),
                                systemImage: "flame.fill"
                            )
                            .foregroundStyle(.orange)
                            .font(.caption.weight(.semibold))
                        }
                    }
                }

                Toggle("Optimizar para batería".localized, isOn: Binding(
                    get: { monitor.powerState.isOptimizeForBatteryEnabled },
                    set: { monitor.powerState.isOptimizeForBatteryEnabled = $0 }
                ))
                if monitor.powerState.isOptimizeForBatteryEnabled {
                    Text("Prioriza el silencio y la autonomía reduciendo la agresividad de los ventiladores.".localized)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }



                Button("Ver cómo aprende el motor inteligente".localized) {
                    showLearningInsights = true
                }
                .buttonStyle(.link)
                .padding(.top, 4)

            } header: {
                Text("Funciones Inteligentes".localized)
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

                Button("+ Crear nuevo perfil (Velocidad/Nombre)...".localized) {
                    showCreateProfileSheet = true
                }

                Button("Editar curvas y reglas por sensor...".localized) {
                    showProfileEditor = true
                }

                LabeledContent("Silencio".localized, value: "Más frío".localized)
                Slider(value: $monitor.coolingPreference, in: 0...1)

                if let decision = monitor.activeDecision {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(decision.summary, systemImage: "brain.head.profile")
                            .font(.subheadline.weight(.semibold))
                        Text(decision.factors.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                ThermalAlertsSettings.content(service: monitor.alertService)

                Button("Exportar historial CSV".localized) {
                    monitor.exportHistoryCSV()
                }
                if let message = monitor.historyExportMessage {
                    Text(message.localized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Control Pro y Predictive Cooling".localized)
            }

            Section {
                Toggle("Mostrar temperatura".localized, isOn: $showMenuBarTemp)
                Toggle("Mostrar RPM".localized, isOn: $showMenuBarFanSpeed)

                Picker("Sensor a vigilar".localized, selection: $monitor.selectedMenuBarSensorId) {
                    Text("CPU Promedio".localized).tag("")
                    ForEach(monitor.sensors) { sensor in
                        Text(sensor.name).tag(sensor.id)
                    }
                }
            } header: {
                Text("Barra de Menú".localized)
            }

            Section {
                Slider(value: $pollingInterval, in: 1...10, step: 0.5) {
                    Text("Intervalo de Lectura".localized)
                }
                Text("Frecuencia: %@ segundos".localized(String(format: "%.1f", pollingInterval)))
                    .foregroundStyle(.secondary)
                    .font(.caption)
            } header: {
                Text("Monitoreo SMC".localized)
            }

            Section {
                LabeledContent("Estado".localized) {
                    Label(
                        controlAuthorizationLabel.localized,
                        systemImage: monitor.canControlFans ? "checkmark.shield.fill" : "lock.shield.fill"
                    )
                    .foregroundStyle(monitor.canControlFans ? .green : .orange)
                }

                if !monitor.hasAcceptedCurrentAgreement {
                    Text("El control activo permanece bloqueado hasta aceptar el acuerdo. El monitoreo térmico continúa disponible.".localized)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button("Revisar y aceptar acuerdo".localized) {
                        showAgreement = true
                    }
                    .buttonStyle(.borderedProminent)
                } else if !monitor.canControlFans {
                    Text("La autorización permite cambiar las RPM. El monitoreo de temperaturas funciona sin ella.".localized)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button {
                        monitor.installPrivilegedHelper()
                    } label: {
                        if monitor.isInstallingHelper {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Autorizar control".localized, systemImage: "lock.open.fill")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(monitor.isInstallingHelper)
                }

                if monitor.helperAvailable {
                    Button("Eliminar componente de control".localized, role: .destructive) {
                        showRemoveHelperConfirmation = true
                    }
                    .disabled(monitor.isRemovingHelper)
                }
            } header: {
                Text("Control de Ventiladores".localized)
            }

            Section {
                LabeledContent("Compatibilidad".localized) {
                    Label(
                        monitor.compatibility.status.localized,
                        systemImage: monitor.compatibility.isSupportedOS && monitor.compatibility.isSupportedArchitecture
                            ? "checkmark.seal.fill"
                            : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(
                        monitor.compatibility.isSupportedOS && monitor.compatibility.isSupportedArchitecture
                            ? .green
                            : .orange
                    )
                }
                LabeledContent("Equipo".localized, value: monitor.compatibility.modelIdentifier)
                LabeledContent("Chip".localized, value: monitor.compatibility.chipGeneration.rawValue)
                LabeledContent("Sistema".localized, value: monitor.compatibility.osVersion)

                Button("Generar paquete de soporte".localized) {
                    monitor.generateSupportPackage()
                }
                if let message = monitor.supportPackageMessage {
                    Text(message.localized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Compatibilidad y diagnóstico".localized)
            }

            Section {
                HStack(spacing: 12) {
                    Image(systemName: "fan.fill")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.blue)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ventilador macOS".localized)
                            .font(.headline)
                        Text("Versión %@ • Apple Silicon Native".localized(appVersion))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("Creada por Diego Verdezoto · Team STAT")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 8)

                Button("Acuerdo de usuario y privacidad".localized) {
                    showAgreement = true
                }
                .buttonStyle(.link)

                SignedUpdateSettings(service: monitor.updateService)
            } header: {
                Text("Acerca de".localized)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Ajustes".localized)
        .onChange(of: pollingInterval) {
            monitor.refreshPollingInterval()
        }
        .sheet(isPresented: $showLearningInsights) {
            VStack {
                HStack {
                    Text("Motor inteligente local".localized)
                        .font(.headline)
                    Spacer()
                    Button("Cerrar".localized) { showLearningInsights = false }
                }
                .padding()
                Divider()
                LearningInsightsView(engine: monitor.learningEngine)
                    .padding()
            }
            .frame(width: 680, height: 680)
        }
        .sheet(isPresented: $showAgreement) {
            UserAgreementView(
                isAlreadyAccepted: monitor.hasAcceptedCurrentAgreement,
                onAccept: { monitor.acceptCurrentAgreement() }
            )
        }
        .sheet(isPresented: $showProfileEditor) {
            FanProfileEditorView(monitor: monitor)
        }
        .sheet(isPresented: $showCreateProfileSheet) {
            QuickCreateProfileSheet(monitor: monitor)
        }
        .alert("Eliminar componente privilegiado".localized, isPresented: $showRemoveHelperConfirmation) {
            Button("Cancelar".localized, role: .cancel) {}
            Button("Restaurar y eliminar".localized, role: .destructive) {
                monitor.removePrivilegedHelper()
            }
        } message: {
            Text("Los ventiladores volverán a Automático y se anulará el registro del servicio XPC administrado por macOS. La app continuará funcionando en modo de solo monitoreo.".localized)
        }
        .onAppear {
            let systemEnabled = LaunchAtLoginManager.isEnabled
            if launchAtLogin != systemEnabled {
                launchAtLogin = systemEnabled
            }
        }
        .onChange(of: launchAtLogin) { _, newValue in
            LaunchAtLoginManager.setEnabled(newValue)
        }
    }

    private var controlAuthorizationLabel: String {
        if !monitor.hasAcceptedCurrentAgreement { return "Acuerdo pendiente" }
        return monitor.canControlFans ? "Autorizado" : "Solo lectura"
    }
}
