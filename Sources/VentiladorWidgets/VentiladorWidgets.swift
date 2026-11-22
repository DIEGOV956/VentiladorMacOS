import AppIntents
import SwiftUI
import VentiladorAutomationCore
import WidgetKit

@main
struct VentiladorWidgetBundle: WidgetBundle {
    var body: some Widget {
        VentiladorThermalWidget()
        AutomaticFanControl()
        IntelligentFanControl()
    }
}

struct ThermalEntry: TimelineEntry {
    let date: Date
    let snapshot: SharedThermalSnapshot?
    let sharingConfigured: Bool
}

struct ThermalTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> ThermalEntry {
        ThermalEntry(date: Date(), snapshot: nil, sharingConfigured: false)
    }

    func getSnapshot(in context: Context, completion: @escaping (ThermalEntry) -> Void) {
        completion(entry(at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ThermalEntry>) -> Void) {
        let now = Date()
        let current = entry(at: now)
        var entries = [current]
        if let snapshot = current.snapshot, snapshot.isFresh(at: now) {
            // Expire the displayed measurement independently of the system's
            // refresh budget. A widget must never imply that old data is live.
            entries.append(
                ThermalEntry(
                    date: snapshot.timestamp.addingTimeInterval(61), snapshot: snapshot,
                    sharingConfigured: current.sharingConfigured))
        }
        if let snapshot = current.snapshot {
            let expires = snapshot.timestamp.addingTimeInterval(24 * 60 * 60 + 1)
            if expires > now {
                entries.append(ThermalEntry(date: expires, snapshot: nil, sharingConfigured: current.sharingConfigured))
            }
        }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(5 * 60))))
    }

    private func entry(at date: Date) -> ThermalEntry {
        let store = SharedSnapshotStore.configured()
        return ThermalEntry(date: date, snapshot: store.read(), sharingConfigured: store.directory != nil)
    }
}

struct VentiladorThermalWidget: Widget {
    let kind = "VentiladorThermalWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ThermalTimelineProvider()) { entry in
            ThermalWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Estado térmico de Ventilador")
        .description("Última lectura fechada y cambios de modo mediante la app autorizada, sin abrir el panel.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct ThermalWidgetView: View {
    let entry: ThermalEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Ventilador", systemImage: "fan")
                .font(.headline)
            if let snapshot = entry.snapshot,
                (0...24 * 60 * 60).contains(entry.date.timeIntervalSince(snapshot.timestamp))
            {
                Text("\(snapshot.maximumTemperature, specifier: "%.1f") °C")
                    .font(.system(.largeTitle, design: .rounded).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(snapshot.isFresh(at: entry.date) ? .primary : .secondary)
                    .accessibilityLabel("Máxima registrada \(snapshot.maximumTemperature) grados Celsius")
                Text(snapshot.isFresh(at: entry.date) ? snapshot.profileName : "Lectura anterior")
                    .font(.caption).lineLimit(1)
                Text(snapshot.timestamp, format: .dateTime.day().month(.abbreviated).hour().minute())
                    .font(.caption2).foregroundStyle(.secondary)
                    .accessibilityLabel("Hora de la lectura")
            } else {
                Text("Sin datos recientes").font(.subheadline)
                Text(
                    entry.sharingConfigured
                        ? "Abre Ventilador para actualizar la lectura."
                        : "Lectura compartida no disponible en esta compilación."
                )
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if family == .systemMedium {
                HStack {
                    Button(intent: SetNativeFanModeIntent(mode: .automatic)) {
                        Label("Automático", systemImage: "apple.logo")
                    }
                    Button(intent: SetNativeFanModeIntent(mode: .intelligent)) {
                        Label("Inteligente", systemImage: "fan")
                    }
                }
                .buttonStyle(.bordered)
                .font(.caption)
            } else {
                Link("Abrir panel", destination: URL(string: "ventilador://dashboard")!)
                    .font(.caption)
            }
        }
        .widgetURL(URL(string: "ventilador://dashboard"))
    }
}

struct VentiladorWidgetIntentsPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [VentiladorAutomationIntentsPackage.self] }
}

struct AutomaticFanControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "VentiladorAutomaticControl") {
            ControlWidgetButton(action: SetNativeFanModeIntent(mode: .automatic)) {
                Label("Automático", systemImage: "apple.logo")
            }
        }
        .displayName("Ventilación automática")
        .description("Devuelve el control a macOS sin abrir el panel.")
    }
}

struct IntelligentFanControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "VentiladorIntelligentControl") {
            ControlWidgetButton(action: SetNativeFanModeIntent(mode: .intelligent)) {
                Label("Inteligente", systemImage: "fan")
            }
        }
        .displayName("Ventilación inteligente")
        .description("Solicita Inteligente en la app autorizada sin abrir el panel.")
    }
}
