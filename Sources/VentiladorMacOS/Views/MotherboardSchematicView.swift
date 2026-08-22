// MotherboardSchematicView.swift
// Adaptive thermal map inspired by the original Control Deck.

import SwiftUI

struct MotherboardSchematicView: View {
    @EnvironmentObject private var monitor: FanMonitorService
    @ObservedObject private var langManager = LanguageManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "memorychip")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Diagrama térmico de la Mac".localized)
                        .font(.headline)
                    Text("Flujo en vivo entre ventiladores y componentes".localized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Label(
                    (monitor.isConnected ? "Datos en vivo" : "Sin conexión").localized,
                    systemImage: monitor.isConnected ? "dot.radiowaves.left.and.right" : "exclamationmark.triangle"
                )
                .font(.caption.weight(.semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(monitor.isConnected ? .green : .red)
            }
            .padding(16)

            Divider()

            GeometryReader { geometry in
                let width = geometry.size.width
                let height = geometry.size.height
                let componentWidth = min(max(width * 0.135, 104), 150)
                let componentHeight = min(max(height * 0.22, 84), 116)
                let memoryTemperature = monitor.representativeTemperature(for: .memory)
                let ssdTemperature = monitor.representativeTemperature(for: .ssd)
                let batteryTemperature = monitor.representativeTemperature(for: .battery)
                let ambientTemperature = monitor.representativeTemperature(for: .ambient)
                let bottomRow = MotherboardBottomRowLayout(
                    availableWidth: width,
                    componentWidth: componentWidth,
                    hasAmbient: ambientTemperature != nil
                )

                ZStack {
                    ThermalTraceCanvas(
                        batteryXFraction: bottomRow.batteryCenterX / max(width, 1),
                        ambientXFraction: bottomRow.ambientCenterX.map { $0 / max(width, 1) },
                        hasAmbient: ambientTemperature != nil
                    )

                    ZStack {
                            if let leftFan = monitor.fans.first {
                                FanMapNode(fan: leftFan)
                                    .frame(width: 104, height: 116)
                                    .position(
                                        x: width * MotherboardNodeGrid.leftFanX,
                                        y: height * MotherboardNodeGrid.primaryY
                                    )
                            } else {
                                FanMapPlaceholder(title: "FAN L")
                                    .frame(width: 104, height: 116)
                                    .position(
                                        x: width * MotherboardNodeGrid.leftFanX,
                                        y: height * MotherboardNodeGrid.primaryY
                                    )
                            }

                            ComponentMapNode(
                                title: "MEMORIA UNIFICADA",
                                category: .memory,
                                temperature: memoryTemperature
                            )
                            .frame(width: componentWidth, height: componentHeight)
                            .position(
                                x: width * MotherboardNodeGrid.memoryX,
                                y: height * MotherboardNodeGrid.secondaryY
                            )

                            ComponentMapNode(
                                title: "M-CHIP CPU",
                                category: .cpu,
                                temperature: monitor.representativeTemperature(for: .cpu)
                            )
                            .frame(width: componentWidth, height: componentHeight)
                            .position(
                                x: width * MotherboardNodeGrid.cpuX,
                                y: height * MotherboardNodeGrid.primaryY
                            )

                            ComponentMapNode(
                                title: "M-GPU",
                                category: .gpu,
                                temperature: monitor.representativeTemperature(for: .gpu)
                            )
                            .frame(width: componentWidth, height: componentHeight)
                            .position(
                                x: width * MotherboardNodeGrid.gpuX,
                                y: height * MotherboardNodeGrid.primaryY
                            )

                            ComponentMapNode(
                                title: "SSD",
                                category: .ssd,
                                temperature: ssdTemperature
                            )
                            .frame(width: componentWidth, height: componentHeight)
                            .position(
                                x: width * MotherboardNodeGrid.ssdX,
                                y: height * MotherboardNodeGrid.secondaryY
                            )
                            .help(
                                ssdTemperature == nil
                                    ? "Este Mac no publica un sensor SSD accesible mediante SMC; no es una falla de la unidad.".localized
                                    : "Temperatura SSD".localized
                            )

                            if monitor.fans.count > 1 {
                                FanMapNode(fan: monitor.fans[1])
                                    .frame(width: 104, height: 116)
                                    .position(
                                        x: width * MotherboardNodeGrid.rightFanX,
                                        y: height * MotherboardNodeGrid.primaryY
                                    )
                            } else {
                                FanMapPlaceholder(title: "FAN R")
                                    .frame(width: 104, height: 116)
                                    .position(
                                        x: width * MotherboardNodeGrid.rightFanX,
                                        y: height * MotherboardNodeGrid.primaryY
                                    )
                            }

                            ComponentMapNode(
                                title: "BATERÍA",
                                category: .battery,
                                temperature: batteryTemperature,
                                horizontal: ambientTemperature == nil
                            )
                            .frame(width: bottomRow.batteryWidth, height: 78)
                            .position(x: bottomRow.batteryCenterX, y: height * MotherboardNodeGrid.bottomY)

                            if let ambientTemperature, let ambientCenterX = bottomRow.ambientCenterX {
                                ComponentMapNode(
                                    title: "AMBIENTE",
                                    category: .ambient,
                                    temperature: ambientTemperature
                                )
                                .frame(width: componentWidth, height: 78)
                                .position(x: ambientCenterX, y: height * MotherboardNodeGrid.bottomY)
                            }
                    }
                    .frame(width: width, height: height)
                }
                .padding(16)
            }
            .frame(minHeight: 390)
        }
        .accessibilityElement(children: .contain)
    }

}

enum MotherboardNodeGrid {
    // Every pair adds up to 1.0, keeping the composition mirrored around
    // the exact horizontal center regardless of window width.
    static let leftFanX: CGFloat = 0.08
    static let rightFanX: CGFloat = 0.92
    static let memoryX: CGFloat = 0.26
    static let ssdX: CGFloat = 0.74
    static let cpuX: CGFloat = 0.41
    static let gpuX: CGFloat = 0.59

    static let secondaryY: CGFloat = 0.29
    static let primaryY: CGFloat = 0.46
    static let bottomY: CGFloat = 0.76
}

struct MotherboardBottomRowLayout: Sendable {
    let batteryWidth: CGFloat
    let batteryCenterX: CGFloat
    let ambientCenterX: CGFloat?
    let separation: CGFloat

    init(
        availableWidth: CGFloat,
        componentWidth: CGFloat,
        hasBattery: Bool = true,
        hasAmbient: Bool
    ) {
        separation = min(max(availableWidth * 0.035, 24), 40)
        batteryWidth = hasBattery
            ? (hasAmbient
                ? componentWidth
                : min(max(availableWidth * 0.48, 250), 480))
            : 0

        let rowWidth = batteryWidth + (hasBattery && hasAmbient ? separation : 0) +
            (hasAmbient ? componentWidth : 0)
        let leading = max((availableWidth - rowWidth) / 2, 12)
        batteryCenterX = leading + batteryWidth / 2
        ambientCenterX = hasAmbient
            ? leading + batteryWidth + (hasBattery ? separation : 0) + componentWidth / 2
            : nil
    }

    func horizontalGap(toAmbientWithWidth ambientWidth: CGFloat) -> CGFloat? {
        guard let ambientCenterX else { return nil }
        let batteryTrailing = batteryCenterX + batteryWidth / 2
        let ambientLeading = ambientCenterX - ambientWidth / 2
        return ambientLeading - batteryTrailing
    }
}

private struct ThermalTraceCanvas: View {
    let batteryXFraction: CGFloat
    let ambientXFraction: CGFloat?
    let hasAmbient: Bool

    var body: some View {
        Canvas { context, size in
            var mainTrace = Path()
            mainTrace.move(to: CGPoint(x: size.width * 0.13, y: size.height * MotherboardNodeGrid.primaryY))
            mainTrace.addLine(to: CGPoint(x: size.width * 0.87, y: size.height * MotherboardNodeGrid.primaryY))

            var branches = Path()
            branches.move(to: CGPoint(x: size.width * MotherboardNodeGrid.memoryX, y: size.height * 0.42))
            branches.addLine(to: CGPoint(x: size.width * MotherboardNodeGrid.memoryX, y: size.height * 0.35))
            branches.move(to: CGPoint(x: size.width * MotherboardNodeGrid.ssdX, y: size.height * 0.42))
            branches.addLine(to: CGPoint(x: size.width * MotherboardNodeGrid.ssdX, y: size.height * 0.35))

            branches.move(to: CGPoint(x: size.width * 0.50, y: size.height * 0.52))
            branches.addLine(to: CGPoint(x: size.width * 0.50, y: size.height * 0.62))
            branches.addLine(to: CGPoint(x: size.width * batteryXFraction, y: size.height * 0.70))

            if hasAmbient, let ambientXFraction {
                branches.move(to: CGPoint(x: size.width * MotherboardNodeGrid.gpuX, y: size.height * 0.52))
                branches.addLine(to: CGPoint(x: size.width * MotherboardNodeGrid.gpuX, y: size.height * 0.61))
                branches.addLine(to: CGPoint(x: size.width * ambientXFraction, y: size.height * 0.70))
            }

            context.stroke(
                mainTrace,
                with: .linearGradient(
                    Gradient(colors: [.cyan.opacity(0.4), .pink.opacity(0.5), .orange.opacity(0.4)]),
                    startPoint: CGPoint(x: 0, y: size.height * 0.46),
                    endPoint: CGPoint(x: size.width, y: size.height * 0.46)
                ),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [7, 5])
            )
            context.stroke(
                branches,
                with: .color(.purple.opacity(0.32)),
                style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [4, 4])
            )
        }
        .accessibilityHidden(true)
    }
}

private struct ComponentMapNode: View {
    let title: String
    let category: SensorCategory
    let temperature: Double?
    var horizontal = false
    @ObservedObject private var langManager = LanguageManager.shared

    var body: some View {
        Group {
            if horizontal {
                HStack(spacing: 12) {
                    nodeIcon
                    nodeText
                    Spacer()
                    temperatureText
                }
            } else {
                VStack(spacing: 7) {
                    nodeIcon
                    nodeText
                    temperatureText
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassEffect(
            .regular.tint(category.accentColor.opacity(0.08)),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    private var nodeIcon: some View {
        Image(systemName: category.systemImage)
            .font(.title3.weight(.semibold))
            .foregroundStyle(category.accentColor)
    }

    private var nodeText: some View {
        Text(title.localized)
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
    }

    @ViewBuilder
    private var temperatureText: some View {
        if let temperature {
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(temperature, format: .number.precision(.fractionLength(1)))
                    .font(.headline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(color(for: temperature))
                Text("°C")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("No expuesto".localized)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }

    private func color(for temperature: Double) -> Color {
        switch temperature {
        case ..<55: .green
        case ..<75: .yellow
        case ..<88: .orange
        default: .red
        }
    }
}

private struct FanMapPlaceholder: View {
    let title: String

    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: "fan")
                .resizable()
                .scaledToFit()
                .frame(width: 38, height: 38)
                .foregroundStyle(.secondary)

            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)

            Text("No expuesto".localized)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassEffect(
            .regular.tint(Color.secondary.opacity(0.06)),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }
}

private struct FanMapNode: View {
    let fan: Fan
    @ObservedObject private var langManager = LanguageManager.shared

    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: "fan.fill")
                .resizable()
                .scaledToFit()
                .frame(width: 42, height: 42)
                .foregroundStyle(fanColor)

            Text(fan.id == 0 ? "FAN L" : fan.id == 1 ? "FAN R" : "FAN \(fan.id + 1)")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)

            if fan.isStopped && fan.mode == .auto {
                Text("DETENIDO".localized)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            } else {
                Text(fan.actualRPM, format: .number.precision(.fractionLength(0)))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: fan.actualRPM))
                Text("RPM")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassEffect(
            .regular.tint(fanColor.opacity(0.10)),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    private var fanColor: Color {
        switch fan.speedPercentage {
        case ..<0.5: .cyan
        case ..<0.8: .orange
        default: .red
        }
    }
}
