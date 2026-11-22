// VentiladorMacOSApp.swift
// Main application entry point — Menu-bar-resident app (no Dock icon).
// The main dashboard window can be opened on demand from the menu bar popover.

import SwiftUI
import AppKit
import VentiladorAutomationCore

// MARK: - App Delegate (Dock hiding and reopening)

/// Configures the app as an accessory (LSUIElement-style) so it runs
/// primarily in the menu bar, but transitions cleanly to a regular app
/// when the main dashboard is opened or when reopened from Finder/Launchpad.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var openDashboardHandler: (() -> Void)?
    @MainActor private static var externalURLHandler: ((URL) -> Void)?
    @MainActor private static var pendingExternalURLs: [URL] = []

    @MainActor static func installExternalURLHandler(_ handler: @escaping (URL) -> Void) {
        externalURLHandler = handler
        let pending = pendingExternalURLs
        pendingExternalURLs.removeAll()
        for url in pending { handler(url) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls.prefix(8) {
            if let handler = Self.externalURLHandler { handler(url) }
            else { Self.pendingExternalURLs = Array((Self.pendingExternalURLs + [url]).suffix(8)) }
        }
    }

    @MainActor static func openDashboard(using openWindow: OpenWindowAction? = nil) {
        AppWindowCoordinator.shared.open(.dashboard) {
            if let openWindow {
                openWindow(id: "main")
            } else {
                openDashboardHandler?()
            }
        }
    }

    @MainActor static func openSettings(using openSettings: OpenSettingsAction) {
        AppWindowCoordinator.shared.open(.settings) { openSettings() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MenuBarIconPreferences.removeLegacyStyleSelection()
        SettingsPreferenceMigration.apply(defaults: .standard)
        #if DEBUG
        // Visual QA can check both appearances without changing macOS settings.
        // These flags only affect the hardware-isolated preview process.
        if CommandLine.arguments.contains("--ui-preview") {
            if CommandLine.arguments.contains("--preview-dark") {
                NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
            } else if CommandLine.arguments.contains("--preview-light") {
                NSApplication.shared.appearance = NSAppearance(named: .aqua)
            }
        }
        #endif
        if CommandLine.arguments.contains("--open-dashboard") {
            NSApplication.shared.setActivationPolicy(.regular)
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }
        // Hide from Dock — the app lives exclusively in the menu bar by default
        AppWindowCoordinator.shared.synchronizeActivationPolicy()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppWindowCoordinator.shared.handleApplicationReopen()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
}

struct VentiladorMacOSApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismissWindow) private var dismissWindow
    @StateObject private var monitor = FanMonitorService(
        previewMode: CommandLine.arguments.contains("--ui-preview")
    )
    @AppStorage("menuBarDualDisplay") private var menuBarDualDisplay = false
    @AppStorage("menuBarDynamicColor") private var menuBarDynamicColor = true
    @State private var showWelcomeSheet = false
    @State private var automationRequest: AutomationCommand?

    var body: some Scene {
        // The dashboard stays hidden on a normal menu-bar launch. macOS 27's
        // scene launch behavior also gives visual QA an explicit opt-in path.
        Window("Ventilador macOS", id: "main") {
            dashboardContent
        }
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(
            CommandLine.arguments.contains("--open-dashboard") ? .presented : .suppressed
        )

        Window("Evaluación e informes".localized, id: "learning-report") {
            LearningInsightsView(engine: monitor.learningEngine)
                .frame(minWidth: 640, minHeight: 500)
                .appTheme()
                .background(AppWindowRegistration(role: .learningReport))
        }
        .defaultSize(width: 760, height: 760)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)

        Window("Revisar cambio de ventilación".localized, id: "automation-review") {
            Group {
                if let request = automationRequest {
                    AutomationReviewView(request: request, monitor: monitor) {
                        automationRequest = nil
                        dismissWindow(id: "automation-review")
                    }
                    .id(request.requestID)
                    .appTheme()
                } else {
                    ContentUnavailableView("Sin solicitud pendiente".localized, systemImage: "checkmark.circle")
                        .frame(minWidth: 460, minHeight: 240)
                }
            }
            .background(AppWindowRegistration(role: .automationReview))
        }
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .windowResizability(.contentSize)

        // Menu bar presence (always visible)
        MenuBarExtra {
            MenuBarView(monitor: monitor)
                .appTheme()
        } label: {
            MenuBarStatusLabel(monitor: monitor)
                .onAppear {
                    configureOpenDashboardHandler()
                }
        }
        .menuBarExtraStyle(.window)

        #if DEBUG
        // Inspect the compact panel without opening a hardware-control session
        // or competing with the installed app's status item during visual QA.
        Window("Vista de prueba del menú", id: "menu-preview") {
            if CommandLine.arguments.contains("--ui-preview") {
                MenuBarView(monitor: monitor)
                    .appTheme()
            }
        }
        .defaultSize(width: 344, height: 720)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(
            CommandLine.arguments.contains("--ui-preview") &&
            CommandLine.arguments.contains("--preview-menu-panel") ? .presented : .suppressed
        )
        #endif

        Settings {
            SettingsView()
                .environmentObject(monitor)
                .appTheme()
                .frame(minWidth: 500, minHeight: 540)
                .background(AppWindowRegistration(role: .settings))
        }
        .restorationBehavior(.disabled)
        .commands {
            DashboardCommands()
            CommandGroup(replacing: .appSettings) {
                Button("Ajustes".localized + "…") {
                    AppDelegate.openSettings(using: openSettings)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {
                Button("Abrir panel de control".localized) {
                    AppDelegate.openDashboard(using: openWindow)
                }
                .keyboardShortcut("o", modifiers: .command)
            }
            CommandGroup(after: .windowList) {
                Button("Panel de control".localized) {
                    AppDelegate.openDashboard(using: openWindow)
                }
                .keyboardShortcut("0", modifiers: .command)
                Button("Evaluación e informes".localized) { openWindow(id: "learning-report") }
                    .keyboardShortcut("5", modifiers: [.command, .option])
            }
            CommandMenu("Ventilador".localized) {
                Section {
                    Button(action: requestAutomaticFromMenu) {
                        fanCommandLabel("Modo Auto".localized, isSelected: isAutomaticModeConfirmed)
                    }
                    .keyboardShortcut("1", modifiers: [.command, .control])
                    .disabled(!fanMenuControlState.canRequestAutomaticControl)

                    Button {
                        guard monitor.activateSmartMode() else { return }
                        HapticFeedback.performAlignment()
                    } label: {
                        let mode = MenuBarPresentationPolicy.unifiedMode(in: monitor.fans)
                        fanCommandLabel("Modo Inteligente".localized, isSelected: mode == .smart || mode == .gamer)
                    }
                    .keyboardShortcut("2", modifiers: [.command, .control])
                    .disabled(!fanMenuControlState.canActivateProfile)

                    Button {
                        for fan in monitor.fans {
                            let rpm = fan.minimumRPM + (fan.maximumRPM - fan.minimumRPM) * 0.5
                            monitor.setFanTargetRPM(fan.id, rpm: rpm)
                        }
                        HapticFeedback.performAlignment()
                    } label: {
                        fanCommandLabel(
                            "Modo Manual (50 %)".localized,
                            isSelected: MenuBarPresentationPolicy.matchesManualTarget(in: monitor.fans, range: 0.45...0.55))
                    }
                    .keyboardShortcut("3", modifiers: [.command, .control])
                    .disabled(!fanMenuControlState.canActivateProfile)

                    Button {
                        for fan in monitor.fans {
                            let rpm = fan.maximumRPM
                            monitor.setFanTargetRPM(fan.id, rpm: rpm)
                        }
                        HapticFeedback.performAlignment()
                    } label: {
                        fanCommandLabel(
                            "Modo Manual (Máximo)".localized,
                            isSelected: MenuBarPresentationPolicy.matchesManualTarget(in: monitor.fans, range: 0.95...1))
                    }
                    .keyboardShortcut("4", modifiers: [.command, .control])
                    .disabled(!fanMenuControlState.canActivateProfile)
                }

                if !monitor.profileStore.fixedSpeedProfiles.isEmpty {
                    Divider()
                    Menu("Perfiles".localized) {
                        let activeProfile = CoolingProfileMenuPresentation(monitor: monitor, store: monitor.profileStore)
                            .activeProfile
                        ForEach(monitor.profileStore.fixedSpeedProfiles) { profile in
                            Button {
                                guard monitor.activateProfile(profile) else { return }
                                HapticFeedback.performAlignment()
                            } label: {
                                let name = ProfileMenuPresentationPolicy.displayName(for: profile) { $0.localized }
                                let title = profile.fixedSpeedRPM.map { "\(name) (\($0) RPM)" } ?? name
                                fanCommandLabel(title, isSelected: activeProfile?.id == profile.id)
                            }
                        }
                    }
                    .disabled(!fanMenuControlState.canActivateProfile)
                }

                Divider()
                Button("Restablecer a Automático de macOS".localized, action: requestAutomaticFromMenu)
                    .keyboardShortcut("0", modifiers: [.command, .control])
                    .disabled(!fanMenuControlState.canRequestAutomaticControl || isAutomaticModeConfirmed)
            }
            CommandGroup(replacing: .help) {
                Button("Ayuda de Ventilador macOS".localized) {
                    if let url = URL(string: "https://github.com/DIEGOV956/VentiladorMacOS#readme") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("Reportar un problema…".localized) {
                    if let url = URL(string: "https://github.com/DIEGOV956/VentiladorMacOS/issues") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Divider()
                Button("Bienvenida y cómo funciona".localized) {
                    AppDelegate.openDashboard(using: openWindow)
                    showWelcomeSheet = true
                }
                Button("Notas de la versión".localized) {
                    if let url = URL(string: "https://github.com/DIEGOV956/VentiladorMacOS/releases") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }

    private var fanMenuControlState: FanMenuControlState {
        FanMenuControlState(monitor: monitor)
    }

    private var isAutomaticModeConfirmed: Bool {
        MenuBarPresentationPolicy.unifiedMode(in: monitor.fans) == .auto
            && monitor.pendingFanControls.isEmpty
            && !monitor.isAutomaticRecoveryPending
            && !monitor.isFanTestRunning
    }

    private func requestAutomaticFromMenu() {
        guard fanMenuControlState.requestAutomatic(using: monitor) else { return }
        HapticFeedback.performAlignment()
    }

    @ViewBuilder
    private func fanCommandLabel(_ title: String, isSelected: Bool) -> some View {
        if isSelected {
            Label(title, systemImage: "checkmark")
                .labelStyle(.titleAndIcon)
                .accessibilityAddTraits(.isSelected)
        } else {
            Text(title)
        }
    }

    private var dashboardContent: some View {
        DashboardView(isWelcomePresented: showWelcomeSheet)
            .environmentObject(monitor)
            .navigationTitle("Ventilador macOS")
            .frame(minWidth: 1040, minHeight: 680)
            .appTheme()
            .containerBackground(.clear, for: .window)
            .background(AppWindowRegistration(role: .dashboard))
            .onChange(of: monitor.isDashboardVisible, initial: true) { _, isVisible in
                // A suppressed scene may load while Settings opens. Wait for
                // the dashboard to become key before offering its welcome.
                if isVisible && WelcomeTourPolicy.shouldPresent(defaults: .standard) {
                    showWelcomeSheet = true
                }
            }
            .sheet(isPresented: $showWelcomeSheet) {
                WelcomeHelloView()
            }
    }

    private func configureOpenDashboardHandler() {
        AppDelegate.openDashboardHandler = {
            openWindow(id: "main")
        }
        AppDelegate.installExternalURLHandler { url in
            switch ExternalAppRoute.parse(url) {
            case .dashboard: AppDelegate.openDashboard(using: openWindow)
            case .learning, .report: openWindow(id: "learning-report")
            case .profile(let identifier):
                automationRequest = AutomationCommand(profileID: identifier)
                openWindow(id: "automation-review")
                NSApplication.shared.activate(ignoringOtherApps: true)
            case .review:
                guard let request = FanAutomationBridge.reviewRequest(url: url) else { return }
                automationRequest = request
                openWindow(id: "automation-review")
                NSApplication.shared.activate(ignoringOtherApps: true)
            case nil: break
            }
        }
    }
}

private struct MenuBarStatusLabel: View {
    @ObservedObject var monitor: FanMonitorService
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    @AppStorage("showMenuBarTemp") private var showMenuBarTemp = true
    @AppStorage("showMenuBarFanSpeed") private var showMenuBarFanSpeed = false
    @AppStorage("menuBarDualDisplay") private var menuBarDualDisplay = false
    @AppStorage("menuBarDynamicColor") private var menuBarDynamicColor = true
    @AppStorage("appThemeColor") private var appThemeColor = "blue"

    private func thermalColor(for temp: Double) -> Color {
        guard menuBarDynamicColor, temp.isFinite, temp > 0 else { return .primary }
        if temp < 55 {
            return AppPalette.successText
        } else if temp < 75 {
            return AppPalette.warningText
        } else {
            return AppPalette.dangerText
        }
    }

    var body: some View {
        let temperature = monitor.menuBarTemperature
        let hasValidTemp = temperature > 0 && temperature.isFinite
        let rpm = MenuBarPresentationPolicy.maximumFanRPM(in: monitor.fans)
        let displayTemp = showMenuBarTemp || menuBarDualDisplay
        let displayFan = showMenuBarFanSpeed || menuBarDualDisplay
        let mustShowIcon = (!displayTemp || !hasValidTemp) && !displayFan
        let temperatureReading = hasValidTemp ? String(format: "%.0f", temperature) : nil
        let fanStatus = (monitor.reportedFanCount == 0 ? "Refrigeración pasiva" : "Ventiladores no disponibles").localized
        let fanReading = rpm.map { "\($0.formatted()) RPM" } ?? fanStatus
        let accessibilityReadings: [String?] = [
            "Ventilador macOS",
            displayTemp ? temperatureReading.map { "\($0) °C" } : nil,
            displayFan ? rpm.map { "\($0.formatted()) \("revoluciones por minuto".localized)" } ?? fanStatus : nil
        ]

        HStack(spacing: 4) {
            if showMenuBarIcon || mustShowIcon {
                MenuBarLogoView()
            }

            if displayTemp, let temperatureReading {
                Text("\(temperatureReading)\(displayFan ? "°" : "°C")")
                    .monospacedDigit()
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(thermalColor(for: temperature))

                if displayFan {
                    Text("·")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary.opacity(0.7))
                }
            }

            if displayFan {
                Text(fanReading)
                    .monospacedDigit()
                    .font(.system(size: 12, weight: rpm == nil ? .medium : .semibold))
                    .foregroundStyle(rpm == nil ? Color.secondary : displayTemp ? Color.primary : thermalColor(for: temperature))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityReadings.compactMap { $0 }.joined(separator: ", "))
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            // Forces immediate redraw when settings change
        }
    }
}
