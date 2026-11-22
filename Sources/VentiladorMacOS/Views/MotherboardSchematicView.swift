// MotherboardSchematicView.swift
// Adaptive thermal map inspired by the original Control Deck.

import SwiftUI

struct MotherboardSchematicView: View {
    @Environment(\.appTheme) private var theme
    @EnvironmentObject private var monitor: FanMonitorService
    @ObservedObject private var langManager = LanguageManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "memorychip")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Diagrama térmico de la Mac".localized)
                        .font(.headline)
                    Text("Esquema orientativo; no representa la distribución física del equipo.".localized)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }
                Spacer()
                Label(
                    monitor.thermalConnectionDescription.localized,
                    systemImage: monitor.hasThermalConnection ? "dot.radiowaves.left.and.right" : "exclamationmark.triangle"
                )
                .font(.caption.weight(.semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(monitor.hasThermalConnection ? AppPalette.successText : AppPalette.dangerText)
                .help(monitor.thermalConnectionDescription.localized)
            }
            .padding(16)

            Divider()

            GeometryReader { geometry in
                let width = geometry.size.width
                let height = geometry.size.height
                let memoryTemperature = monitor.representativeTemperature(for: .memory)
                let ssdTemperature = monitor.representativeTemperature(for: .ssd)
                let batteryTemperature = monitor.representativeTemperature(for: .battery)
                let ambientTemperature = monitor.representativeTemperature(for: .ambient)
                let hasMemory = memoryTemperature != nil
                let hasSSD = ssdTemperature != nil
                let layout = MotherboardMapLayout(
                    size: geometry.size,
                    hasAmbient: ambientTemperature != nil,
                    hasMemory: hasMemory,
                    hasSSD: hasSSD
                )

                ZStack {
                    ThermalTraceCanvas(layout: layout)

                    ZStack {
                        if let leftFan = monitor.fans.first {
                            FanMapNode(fan: leftFan, allowsLiveAnimation: monitor.isDashboardVisible)
                                .frame(width: layout.leftFan.width, height: layout.leftFan.height)
                                .position(
                                    x: layout.leftFan.midX,
                                    y: layout.leftFan.midY
                                )
                                .help("Ventilador: %d RPM".localized(leftFan.actualRPM.safeInt))
                        }

                        if hasMemory, let memoryTemperature {
                            ComponentMapNode(
                                title: "MEMORIA",
                                category: .memory,
                                temperature: memoryTemperature
                            )
                            .frame(width: layout.memory.width, height: layout.memory.height)
                            .position(
                                x: layout.memory.midX,
                                y: layout.memory.midY
                            )
                            .help("Temperatura de la memoria unificada".localized)
                        }

                        ComponentMapNode(
                            title: "M-CHIP CPU",
                            category: .cpu,
                            temperature: monitor.representativeTemperature(for: .cpu)
                        )
                        .frame(width: layout.cpu.width, height: layout.cpu.height)
                        .position(
                            x: layout.cpu.midX,
                            y: layout.cpu.midY
                        )
                        .help("Temperatura de los núcleos de CPU del procesador Apple Silicon".localized)

                        ComponentMapNode(
                            title: "M-GPU",
                            category: .gpu,
                            temperature: monitor.representativeTemperature(for: .gpu)
                        )
                        .frame(width: layout.gpu.width, height: layout.gpu.height)
                        .position(
                            x: layout.gpu.midX,
                            y: layout.gpu.midY
                        )
                        .help("Temperatura de los núcleos gráficos integrados (GPU)".localized)

                        if hasSSD, let ssdTemperature {
                            ComponentMapNode(
                                title: "SSD",
                                category: .ssd,
                                temperature: ssdTemperature
                            )
                            .frame(width: layout.ssd.width, height: layout.ssd.height)
                            .position(
                                x: layout.ssd.midX,
                                y: layout.ssd.midY
                            )
                            .help("Temperatura SSD".localized)
                        }

                        if monitor.fans.count > 1 {
                            FanMapNode(fan: monitor.fans[1], allowsLiveAnimation: monitor.isDashboardVisible)
                                .frame(width: layout.rightFan.width, height: layout.rightFan.height)
                                .position(
                                    x: layout.rightFan.midX,
                                    y: layout.rightFan.midY
                                )
                                .help("Ventilador derecho: %d RPM".localized(monitor.fans[1].actualRPM.safeInt))
                        }

                        ComponentMapNode(
                            title: "BATERÍA",
                            category: .battery,
                            temperature: batteryTemperature,
                            horizontal: ambientTemperature == nil
                        )
                        .frame(width: layout.battery.width, height: layout.battery.height)
                        .position(x: layout.battery.midX, y: layout.battery.midY)
                        .help(
                            batteryTemperature == nil
                                ? "Temperatura de la batería no expuesta o no disponible".localized
                                : "Temperatura del paquete de batería del sistema".localized
                        )

                        if let ambientTemperature, let ambient = layout.ambient {
                            ComponentMapNode(
                                title: "AMBIENTE",
                                category: .ambient,
                                temperature: ambientTemperature
                            )
                            .frame(width: ambient.width, height: ambient.height)
                            .position(x: ambient.midX, y: ambient.midY)
                            .help("Temperatura del sensor ambiental dentro del chasis".localized)
                        }
                    }
                    .frame(width: width, height: height)
                }
            }
            .padding(16)
            .frame(minHeight: MotherboardMapLayout.minimumCanvasSize.height + 32)
        }
        .background(AppPalette.surface)
        .tint(theme.accent)
        .accessibilityElement(children: .contain)
    }

}

struct MotherboardMapLayout: Sendable {
    // 650 pt main deck minus its 40 pt padding and this map's 32 pt padding.
    static let minimumCanvasSize = CGSize(width: 578, height: 358)
    static let minimumSeparation: CGFloat = 8

    let leftFan: CGRect
    let rightFan: CGRect
    let memory: CGRect
    let ssd: CGRect
    let cpu: CGRect
    let gpu: CGRect
    let battery: CGRect
    let ambient: CGRect?
    let hasMemory: Bool
    let hasSSD: Bool

    init(size: CGSize, hasAmbient: Bool, hasMemory: Bool = true, hasSSD: Bool = true) {
        self.hasMemory = hasMemory
        self.hasSSD = hasSSD
        let width = size.width
        let componentWidth = min(max(width * 0.135, 112), 150)
        let componentHeight: CGFloat = 104
        let fanSize = CGSize(width: 104, height: 116)
        let bottomHeight: CGFloat = 94

        // At the minimum canvas the rows need 314 pt, plus two 8 pt gaps
        // and symmetric 14 pt margins. Extra height opens up those spaces.
        let extraHeight = max(size.height - Self.minimumCanvasSize.height, 0)
        let verticalMargin: CGFloat = 14 + extraHeight * 0.15
        let rowGap = Self.minimumSeparation + extraHeight * 0.35
        let topY = verticalMargin
        let primaryY = topY + componentHeight + rowGap
        let bottomY = primaryY + fanSize.height + rowGap

        func frame(centerX: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
            CGRect(x: centerX - width / 2, y: y, width: width, height: height)
        }

        let fanCenterX = max(width * 0.08, fanSize.width / 2 + 12)
        leftFan = frame(centerX: fanCenterX, y: primaryY, width: fanSize.width, height: fanSize.height)
        rightFan = frame(centerX: width - fanCenterX, y: primaryY, width: fanSize.width, height: fanSize.height)

        memory = frame(centerX: width * 0.26, y: topY, width: componentWidth, height: componentHeight)
        ssd = frame(centerX: width * 0.74, y: topY, width: componentWidth, height: componentHeight)

        let coreGap = max(Self.minimumSeparation, width * 0.035)
        let cpuCenterX = (width - componentWidth - coreGap) / 2
        let coreY = primaryY + (fanSize.height - componentHeight) / 2
        cpu = frame(centerX: cpuCenterX, y: coreY, width: componentWidth, height: componentHeight)
        gpu = frame(centerX: width - cpuCenterX, y: coreY, width: componentWidth, height: componentHeight)

        if hasAmbient {
            let bottomGap = min(max(width * 0.035, 24), 40)
            let batteryCenterX = (width - componentWidth - bottomGap) / 2
            battery = frame(centerX: batteryCenterX, y: bottomY, width: componentWidth, height: bottomHeight)
            ambient = frame(centerX: width - batteryCenterX, y: bottomY, width: componentWidth, height: bottomHeight)
        } else {
            battery = frame(
                centerX: width / 2,
                y: bottomY,
                width: min(max(width * 0.48, 250), 480),
                height: bottomHeight
            )
            ambient = nil
        }
    }
}

private struct ThermalTraceCanvas: View {
    @Environment(\.appTheme) private var theme
    let layout: MotherboardMapLayout

    var body: some View {
        Canvas { context, size in
            var mainTrace = Path()
            let mainY = layout.cpu.midY
            mainTrace.move(to: CGPoint(x: layout.leftFan.maxX, y: mainY))
            mainTrace.addLine(to: CGPoint(x: layout.rightFan.minX, y: mainY))

            var branches = Path()
            if layout.hasMemory {
                branches.move(to: CGPoint(x: layout.memory.midX, y: layout.memory.maxY))
                branches.addLine(to: CGPoint(x: layout.memory.midX, y: mainY))
            }
            if layout.hasSSD {
                branches.move(to: CGPoint(x: layout.ssd.midX, y: layout.ssd.maxY))
                branches.addLine(to: CGPoint(x: layout.ssd.midX, y: mainY))
            }

            let bottomJunctionY = (layout.leftFan.maxY + layout.battery.minY) / 2
            let batterySourceX = layout.ambient == nil ? size.width / 2 : layout.cpu.midX
            branches.move(to: CGPoint(x: batterySourceX, y: mainY))
            branches.addLine(to: CGPoint(x: batterySourceX, y: bottomJunctionY))
            branches.addLine(to: CGPoint(x: layout.battery.midX, y: layout.battery.minY))

            if let ambient = layout.ambient {
                branches.move(to: CGPoint(x: layout.gpu.midX, y: mainY))
                branches.addLine(to: CGPoint(x: layout.gpu.midX, y: bottomJunctionY))
                branches.addLine(to: CGPoint(x: ambient.midX, y: ambient.minY))
            }

            context.stroke(
                mainTrace,
                with: .linearGradient(
                    Gradient(colors: [
                        theme.accent.opacity(0.4),
                        theme.accent.opacity(0.5),
                        theme.accent.opacity(0.4)
                    ]),
                    startPoint: CGPoint(x: 0, y: mainY),
                    endPoint: CGPoint(x: size.width, y: mainY)
                ),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [7, 5])
            )
            context.stroke(
                branches,
                with: .color(theme.accent.opacity(0.32)),
                style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [4, 4])
            )
        }
        .accessibilityHidden(true)
    }
}

private struct ComponentMapNode: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    let title: String
    let category: SensorCategory
    let temperature: Double?
    var horizontal = false
    @ObservedObject private var langManager = LanguageManager.shared
    @State private var isHovered = false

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
        .background(
            isHovered ? AppPalette.surface : AppPalette.insetSurface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(isHovered && contrast != .increased ? theme.accent.opacity(0.45) : AppPalette.separator, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isHovered)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title.localized)
        .accessibilityValue(temperature.map { "\($0.formatted(.number.precision(.fractionLength(1)))) °C" } ?? (category == .memory ? "Integrado en SoC" : "No expuesto").localized)
    }

    private var nodeIcon: some View {
        Image(systemName: category.systemImage)
            .font(.title3.weight(.semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(theme.accent)
            .accessibilityHidden(true)
    }

    private var nodeText: some View {
        Text(title.localized)
            .font(.caption.weight(.bold))
            .foregroundStyle(AppPalette.secondaryText)
            .lineLimit(category == .memory ? 2 : 1)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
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
                    .foregroundStyle(AppPalette.secondaryText)
            }
        } else {
            Text((category == .memory ? "Integrado en SoC" : "No expuesto").localized)
                .font(.system(size: category == .memory ? 10.5 : 12, weight: .semibold))
                .foregroundStyle(AppPalette.secondaryText)
        }
    }

    private func color(for temperature: Double) -> Color {
        SensorVisualPolicy.temperatureTextColor(for: temperature)
    }
}

private struct FanMapPlaceholder: View {
    let title: String

    var body: some View {
        VStack(spacing: 7) {
            DynamicHalftoneFanView(
                rpm: 0,
                maxRPM: 0,
                isStopped: true,
                color: .secondary.opacity(0.4),
                size: 40,
                allowsLiveAnimation: false
            )

            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundStyle(AppPalette.secondaryText)

            Text("No expuesto".localized)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppPalette.secondaryText)
                .multilineTextAlignment(.center)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            AppPalette.insetSurface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AppPalette.separator, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue("No disponible en este modelo".localized)
    }
}

private struct FanMapNode: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.appTheme) private var theme
    let fan: Fan
    var allowsLiveAnimation: Bool = true
    @ObservedObject private var langManager = LanguageManager.shared
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 7) {
            DynamicHalftoneFanView(
                rpm: fan.actualRPM,
                maxRPM: fan.maximumRPM,
                isStopped: fan.isStopped && fan.mode == .auto,
                color: fanColor,
                size: 44,
                allowsLiveAnimation: allowsLiveAnimation
            )

            Text(fan.id == 0 ? "FAN L" : fan.id == 1 ? "FAN R" : "FAN \(fan.id + 1)")
                .font(.caption2.weight(.bold))
                .foregroundStyle(AppPalette.secondaryText)

            if fan.isStopped && fan.mode == .auto {
                Text("DETENIDO".localized)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(AppPalette.secondaryText)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(fan.actualRPM, format: .number.precision(.fractionLength(0)))
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: fan.actualRPM))
                    Text("RPM")
                        .font(.caption2)
                        .foregroundStyle(AppPalette.secondaryText)
                }
                .lineLimit(1)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            isHovered ? AppPalette.surface : AppPalette.insetSurface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(isHovered && contrast != .increased ? theme.accent.opacity(0.45) : AppPalette.separator, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isHovered)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(fan.id == 0 ? "Ventilador izquierdo".localized : fan.id == 1 ? "Ventilador derecho".localized : "Ventilador %d".localized(fan.id + 1))
        .accessibilityValue(fan.isStopped && fan.mode == .auto ? "Detenido".localized : "\(fan.actualRPM.safeInt) RPM")
        .help(fan.isStopped && fan.mode == .auto
            ? (fan.id == 0 ? "Ventilador izquierdo: Detenido por macOS".localized : fan.id == 1 ? "Ventilador derecho: Detenido por macOS".localized : "Ventilador %d: Detenido".localized(fan.id + 1))
            : (fan.id == 0 ? "Ventilador izquierdo: %d RPM".localized(fan.actualRPM.safeInt) : fan.id == 1 ? "Ventilador derecho: %d RPM".localized(fan.actualRPM.safeInt) : "Ventilador %d: %d RPM".localized(fan.id + 1, fan.actualRPM.safeInt)))
    }

    private var fanColor: Color {
        theme.accent
    }
}
