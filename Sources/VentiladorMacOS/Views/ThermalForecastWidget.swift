// ThermalForecastWidget.swift

import SwiftUI
import Charts

struct ThermalForecastWidget: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject var forecast: ThermalForecastService
    @ObservedObject private var language = LanguageManager.shared
    let currentTemp: Double
    let history: [(date: Date, temperature: Double)]

    private var chartHistory: [(date: Date, temperature: Double)] {
        history.filter { $0.date.timeIntervalSinceReferenceDate.isFinite && Self.validPrediction($0.temperature) != nil }
            .sorted { $0.date < $1.date }
    }

    private static func validPrediction(_ value: Double?) -> Double? {
        guard let value, value.isFinite, (0...150).contains(value) else { return nil }
        return value
    }

    private var prediction30s: Double? { Self.validPrediction(forecast.temp30s) }
    private var prediction60s: Double? { Self.validPrediction(forecast.temp60s) }
    private var secondsToWarning: Double? {
        guard let value = forecast.secondsToWarning, value.isFinite, value >= 0 else { return nil }
        return value
    }

    private let chartHeight: CGFloat = 132

    private var temperatureAxis: ChartAxisLayout {
        ChartAxisLayout(
            values: chartHistory.suffix(30).map(\.temperature) + [prediction30s, prediction60s, 75].compactMap { $0 },
            height: Double(chartHeight),
            minimumSpan: 20
        )
    }

    var body: some View {
        let projectionDate = Date()
        let recentHistory = Array(chartHistory.suffix(30))
        let projectionColor = theme.accent.opacity(contrast == .increased ? 1 : 0.8)
        return VStack(alignment: .leading, spacing: 8) {
            // Encabezado con tendencia
            HStack {
                Image(systemName: trendIcon)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(AppPalette.textColor(for: trendColor))
                    .font(.caption.bold())
                    .symbolEffect(.pulse, isActive: forecast.trend == .rapidRising && !reduceMotion && controlActiveState == .key)
                    .accessibilityHidden(true)
                Text("Pronóstico del punto más caliente".localized)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                if forecast.r2.isFinite && (0.6...1).contains(forecast.r2) {
                    Text("R² \(forecast.r2, format: .number.precision(.fractionLength(2)))")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(AppPalette.secondaryText)
                        .help("Coeficiente de determinación R² del ajuste lineal".localized)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Pronóstico del punto más caliente".localized)
            .accessibilityValue(trendDescription)

            // Mini gráfico histórico + predicción
            if #available(macOS 14.0, *), !chartHistory.isEmpty {
                Chart {
                    // Histórico real
                    ForEach(Array(recentHistory.enumerated()), id: \.offset) { _, point in
                        LineMark(
                            x: .value("Hora".localized, point.date),
                            y: .value("°C", point.temperature),
                            series: .value("Serie".localized, "Historial".localized)
                        )
                        .foregroundStyle(theme.accent)
                        .lineStyle(.init(lineWidth: 2))
                    }

                    // Proyección a 30 s y 60 s
                    if prediction30s != nil || prediction60s != nil, let latest = recentHistory.last {
                        LineMark(
                            x: .value("Hora".localized, latest.date),
                            y: .value("°C", latest.temperature),
                            series: .value("Serie".localized, "Pronóstico".localized)
                        )
                        .foregroundStyle(projectionColor)
                        .lineStyle(.init(lineWidth: 2, dash: [4, 3]))
                    }
                    if let t30 = prediction30s {
                        LineMark(
                            x: .value("Hora".localized, projectionDate.addingTimeInterval(30)),
                            y: .value("°C", t30),
                            series: .value("Serie".localized, "Pronóstico".localized)
                        )
                        .foregroundStyle(projectionColor)
                        .lineStyle(.init(lineWidth: 2, dash: [4, 3]))
                        PointMark(
                            x: .value("Hora".localized, projectionDate.addingTimeInterval(30)),
                            y: .value("°C", t30)
                        )
                        .foregroundStyle(theme.accent)
                        .symbol(.diamond)
                        .symbolSize(30)
                    }
                    if let t60 = prediction60s {
                        LineMark(
                            x: .value("Hora".localized, projectionDate.addingTimeInterval(60)),
                            y: .value("°C", t60),
                            series: .value("Serie".localized, "Pronóstico".localized)
                        )
                        .foregroundStyle(projectionColor)
                        .lineStyle(.init(lineWidth: 2, dash: [4, 3]))
                        PointMark(
                            x: .value("Hora".localized, projectionDate.addingTimeInterval(60)),
                            y: .value("°C", t60)
                        )
                        .foregroundStyle(theme.accent)
                        .symbol(.diamond)
                        .symbolSize(30)
                    }

                    // Reference only; this is not a hardware damage threshold.
                    RuleMark(y: .value("Referencia".localized, 75.0))
                        .foregroundStyle(AppPalette.chartSecondary)
                        .lineStyle(.init(lineWidth: 1, dash: [3, 3]))
                }
                .frame(height: chartHeight)
                .chartYScale(domain: temperatureAxis.domain)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) {
                        AxisValueLabel(format: .dateTime.hour().minute().second())
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: temperatureAxis.ticks) { val in
                        AxisGridLine()
                        AxisValueLabel {
                            if let temperature = val.as(Double.self) {
                                Text("\(temperature.safeInt)°")
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .accessibilityLabel("Gráfico de proyección de temperatura".localized)
                .help("Evolución reciente de temperatura y proyección a 30 y 60 segundos".localized)

                HStack(spacing: 12) {
                    Label("Historial".localized, systemImage: "minus")
                        .foregroundStyle(theme.accent)
                    if prediction30s != nil || prediction60s != nil {
                        Label("Pronóstico".localized, systemImage: "ellipsis")
                            .foregroundStyle(theme.accent)
                    }
                    Spacer()
                    Text("Referencia: 75 °C".localized)
                        .foregroundStyle(AppPalette.secondaryText)
                        .help("Tiempo proyectado hasta 75 °C; no representa un umbral de daño del equipo".localized)
                }
                .font(.caption2)
                .accessibilityElement(children: .combine)
            }

            // Fila de métricas
            HStack(spacing: 10) {
                if let t30 = prediction30s {
                    forecastBadge(
                        label: "en 30 s".localized,
                        value: "\(t30.safeInt)°C",
                        color: SensorVisualPolicy.temperatureColor(for: t30),
                        help: "Temperatura proyectada a 30 segundos según la tendencia actual".localized
                    )
                }
                if let t60 = prediction60s {
                    forecastBadge(
                        label: "en 60 s".localized,
                        value: "\(t60.safeInt)°C",
                        color: SensorVisualPolicy.temperatureColor(for: t60),
                        help: "Temperatura proyectada a 60 segundos según la tendencia actual".localized
                    )
                }
                if let secs = secondsToWarning {
                    forecastBadge(
                        label: "hasta 75 °C".localized,
                        value: secs < 120 ? "\(secs.safeInt) s" : ">2 min",
                        color: secs < 30 ? AppPalette.dangerText : secs < 60 ? AppPalette.warningText : AppPalette.amberText,
                        help: "Tiempo proyectado hasta 75 °C; no representa un umbral de daño del equipo".localized
                    )
                }
                Spacer()
                // Pendiente por minuto
                if forecast.slopePerMinute.isFinite && forecast.slopePerMinute != 0 {
                    Text("\(forecast.slopePerMinute > 0 ? "+" : "")\(String(format: "%.1f°/min", forecast.slopePerMinute))")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(forecast.slopePerMinute > 2 ? AppPalette.dangerText :
                                         forecast.slopePerMinute > 0 ? AppPalette.warningText : AppPalette.successText)
                        .help("Tasa de cambio de temperatura por minuto".localized)
                        .accessibilityLabel("Tasa de cambio térmico".localized)
                        .accessibilityValue("\(String(format: "%.1f", forecast.slopePerMinute)) °C por minuto")
                }
            }

            // Alerta si hay throttle inminente
            if forecast.isThermalAlertImminent {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(AppPalette.dangerText).font(.caption)
                        .accessibilityHidden(true)
                    Text("La tendencia proyecta alcanzar 75 °C pronto".localized)
                        .font(.caption).foregroundStyle(AppPalette.dangerText)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(AppPalette.dangerText.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Aviso de proyección térmica".localized)
            }
        }
        .padding(12)
        .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AppPalette.separator.opacity(contrast == .increased ? 1 : 0.5), lineWidth: 1)
        }
        .tint(theme.accent)
    }

    private var trendIcon: String {
        switch forecast.trend {
        case .rapidRising: return "arrow.up.right.circle.fill"
        case .rising:      return "arrow.up.right"
        case .stable:      return "minus"
        case .cooling:     return "arrow.down.right"
        }
    }

    private var trendColor: Color {
        switch forecast.trend {
        case .rapidRising: return AppPalette.dangerText
        case .rising:      return AppPalette.warningText
        case .stable:      return AppPalette.secondaryText
        case .cooling:     return AppPalette.successText
        }
    }

    private var trendDescription: String {
        switch forecast.trend {
        case .rapidRising: return "Aumento rápido".localized
        case .rising:      return "En aumento".localized
        case .stable:      return "Estable".localized
        case .cooling:     return "Enfriando".localized
        }
    }

    private func forecastBadge(label: String, value: String, color: Color, help: String? = nil) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .default))
                .foregroundStyle(AppPalette.textColor(for: color))
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(AppPalette.secondaryText)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(AppPalette.separator, lineWidth: contrast == .increased ? 1 : 0.5)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .help(help ?? label)
    }
}
