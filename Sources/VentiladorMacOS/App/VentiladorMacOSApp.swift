// VentiladorMacOSApp.swift
// Main application entry point — Menu-bar-resident app (no Dock icon).
// The main dashboard window can be opened on demand from the menu bar popover.

import SwiftUI
import AppKit

// MARK: - App Delegate (Dock hiding)

/// Configures the app as an accessory (LSUIElement-style) so it runs
/// only in the menu bar without showing a Dock icon.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--open-dashboard") {
            NSApplication.shared.setActivationPolicy(.regular)
            NSApplication.shared.activate()
            return
        }
        // Hide from Dock — the app lives exclusively in the menu bar
        NSApplication.shared.setActivationPolicy(.accessory)
    }

}

struct VentiladorMacOSApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var monitor = FanMonitorService(
        previewMode: CommandLine.arguments.contains("--ui-preview")
    )

    var body: some Scene {
        // The dashboard stays hidden on a normal menu-bar launch. macOS 27's
        // scene launch behavior also gives visual QA an explicit opt-in path.
        Window("Ventilador macOS", id: "main") {
            dashboardContent
        }
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(
            CommandLine.arguments.contains("--open-dashboard") ? .presented : .suppressed
        )

        // Menu bar presence (always visible)
        MenuBarExtra {
            MenuBarView(monitor: monitor)
        } label: {
            MenuBarStatusLabel(monitor: monitor)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(monitor)
                .frame(minWidth: 500, minHeight: 540)
        }
    }

    private var dashboardContent: some View {
        DashboardView()
            .environmentObject(monitor)
            .navigationTitle("Ventilador macOS")
            .frame(minWidth: 1040, minHeight: 680)
    }

}

private struct MenuBarStatusLabel: View {
    @ObservedObject var monitor: FanMonitorService
    @AppStorage("showMenuBarTemp") private var showMenuBarTemp = true
    @AppStorage("showMenuBarFanSpeed") private var showMenuBarFanSpeed = false

    var body: some View {
        HStack(spacing: 4) {
            MenuBarLogoView()

            if showMenuBarTemp {
                Text(String(format: "%.0f°", monitor.menuBarTemperature))
                    .monospacedDigit()
                    .font(.system(size: 12, weight: .medium))
            }

            if showMenuBarTemp && showMenuBarFanSpeed && !monitor.fans.isEmpty {
                Text("|")
                    .font(.system(size: 11, weight: .light))
                    .foregroundStyle(.secondary)
            }

            if showMenuBarFanSpeed, let firstFan = monitor.fans.first {
                Text("\(firstFan.actualRPM.safeInt) RPM")
                    .monospacedDigit()
                    .font(.system(size: 11, weight: .medium))
            }
        }
    }
}

struct MenuBarLogoView: View {
    var body: some View {
        Image(systemName: "fan.fill")
    }
}
