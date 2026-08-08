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
            .padding(18)

            Divider()

            GeometryReader { geometry in
                let width = geometry.size.width
                let height = geometry.size.height
                let componentWidth = min(max(width * 0.135, 104), 150)
                let componentHeight = min(max(height * 0.22, 84), 116)
                let ambientTemperature = averageTemperature(for: .ambient)
                let bottomRow = MotherboardBottomRowLayout(
                    availableWidth: width,
                    componentWidth: componentWidth,
                    hasAmbient: ambientTemperature != nil
                )

                ZStack {
                    ThermalTraceCanvas(
                        batteryXFraction: bottomRow.batteryCenterX / max(width, 1),
                        ambientXFraction: bottomRow.ambientCenterX.map { $0 / max(width, 1) }
                    )

                    GlassEffectContainer(spacing: 18) {
                        ZStack {
                            if let leftFan = monitor.fans.first {
                                FanMapNode(fan: leftFan)
                                    .frame(width: 104, height: 116)
                                    .position(x: width * 0.09, y: height * 0.46)
                            }

                            ComponentMapNode(
                                title: "RAM",
                                category: .memory,
                                temperature: averageTemperature(for: .memory)
                            )
                            .frame(width: componentWidth, height: componentHeight)
                            .position(x: width * 0.27, y: height * 0.29)

                            ComponentMapNode(
                                title: "M-CHIP CPU",
                                category: .cpu,
                                temperature: averageTemperature(for: .cpu)
                            )
                            .frame(width: componentWidth, height: componentHeight)
                            .position(x: width * 0.43, y: height * 0.43)

                            ComponentMapNode(
                                title: "M-GPU",
                                category: .gpu,
                                temperature: averageTemperature(for: .gpu)
                            )
                            .frame(width: componentWidth, height: componentHeight)
                            .position(x: width * 0.60, y: height * 0.43)

                            ComponentMapNode(
                                title: "SSD",
                                category: .ssd,
                                temperature: averageTemperature(for: .ssd)
                            )
                            .frame(width: componentWidth, height: componentHeight)
                            .position(x: width * 0.76, y: height * 0.29)

                            if monitor.fans.count > 1 {
                                FanMapNode(fan: monitor.fans[1])
                                    .frame(width: 104, height: 116)
                                    .position(x: width * 0.91, y: height * 0.46)
                            }

                            ComponentMapNode(
                                title: "BATERÍA",
                                category: .battery,
                                temperature: averageTemperature(for: .battery),
                                horizontal: true
                            )
                            .frame(width: bottomRow.batteryWidth, height: 78)
                            .position(x: bottomRow.batteryCenterX, y: height * 0.76)

                            if let ambientTemperature, let ambientCenterX = bottomRow.ambientCenterX {
                                ComponentMapNode(
                                    title: "AMBIENTE",
                                    category: .ambient,
                                    temperature: ambientTemperature
                                )
                                .frame(width: componentWidth, height: 78)
                                .position(x: ambientCenterX, y: height * 0.76)
                            }
                        }
                    }
                }
                .padding(12)
            }
            .frame(minHeight: 390)
        }
        .accessibilityElement(children: .contain)
    }

    private func averageTemperature(for category: SensorCategory) -> Double? {
        let values = monitor.sensors.filter { $0.category == category }.map(\.temperature)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }
}

struct MotherboardBottomRowLayout: Sendable {
    let batteryWidth: CGFloat
    let batteryCenterX: CGFloat
    let ambientCenterX: CGFloat?
    let separation: CGFloat

    init(availableWidth: CGFloat, componentWidth: CGFloat, hasAmbient: Bool) {
        separation = min(max(availableWidth * 0.035, 24), 40)
        batteryWidth = hasAmbient
            ? min(max(availableWidth * 0.32, 220), 340)
            : min(max(availableWidth * 0.48, 250), 480)

        let rowWidth = batteryWidth + (hasAmbient ? separation + componentWidth : 0)
        let leading = max((availableWidth - rowWidth) / 2, 12)
        batteryCenterX = leading + batteryWidth / 2
        ambientCenterX = hasAmbient
            ? leading + batteryWidth + separation + componentWidth / 2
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

    var body: some View {
        Canvas { context, size in
            var mainTrace = Path()
            mainTrace.move(to: CGPoint(x: size.width * 0.12, y: size.height * 0.46))
            mainTrace.addLine(to: CGPoint(x: size.width * 0.27, y: size.height * 0.46))
            mainTrace.addLine(to: CGPoint(x: size.width * 0.36, y: size.height * 0.43))
            mainTrace.addLine(to: CGPoint(x: size.width * 0.67, y: size.height * 0.43))
            mainTrace.addLine(to: CGPoint(x: size.width * 0.76, y: size.height * 0.46))
            mainTrace.addLine(to: CGPoint(x: size.width * 0.88, y: size.height * 0.46))

            var branches = Path()
            branches.move(to: CGPoint(x: size.width * 0.27, y: size.height * 0.42))
            branches.addLine(to: CGPoint(x: size.width * 0.27, y: size.height * 0.34))
            branches.move(to: CGPoint(x: size.width * 0.76, y: size.height * 0.42))
            branches.addLine(to: CGPoint(x: size.width * 0.76, y: size.height * 0.34))
            branches.move(to: CGPoint(x: size.width * 0.51, y: size.height * 0.50))
            branches.addLine(to: CGPoint(x: size.width * 0.51, y: size.height * 0.62))
            branches.addLine(to: CGPoint(x: size.width * batteryXFraction, y: size.height * 0.70))
            if let ambientXFraction {
                branches.move(to: CGPoint(x: size.width * 0.60, y: size.height * 0.50))
                branches.addLine(to: CGPoint(x: size.width * 0.60, y: size.height * 0.61))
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
            Text("N/D")
                .font(.headline)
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
