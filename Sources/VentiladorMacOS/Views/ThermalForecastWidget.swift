// ThermalForecastWidget.swift

import SwiftUI
import Charts

struct ThermalForecastWidget: View {
    @ObservedObject var forecast: ThermalForecastService
    @ObservedObject private var language = LanguageManager.shared
    let currentTemp: Double
    let history: [(date: Date, temperature: Double)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Encabezado con tendencia
            HStack {
                Image(systemName: trendIcon)
                    .foregroundStyle(trendColor)
                    .font(.caption.bold())
                Text("Pronóstico del punto más caliente".localized)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                if forecast.r2 > 0.6 {
                    Text("R² \(String(format: "%.0f%%", forecast.r2 * 100))")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }

            // Mini gráfico histórico + predicción
            if #available(macOS 14.0, *), !history.isEmpty {
                Chart {
                    // Histórico real
                    ForEach(Array(history.suffix(30).enumerated()), id: \.offset) { i, point in
                        LineMark(
                            x: .value("t", point.date),
                            y: .value("°C", point.temperature)
                        )
                        .foregroundStyle(.primary)
                        .lineStyle(.init(lineWidth: 1.5))
                    }

                    // Proyección a 30 s y 60 s
                    if let t30 = forecast.temp30s {
                        PointMark(
                            x: .value("t", Date().addingTimeInterval(30)),
                            y: .value("°C", t30)
                        )
                        .foregroundStyle(.orange)
                        .symbolSize(30)
                        .annotation(position: .top) {
                            Text("\(Int(t30))°")
                                .font(.system(size: 8)).foregroundStyle(.orange)
                        }
                    }
                    if let t60 = forecast.temp60s {
                        PointMark(
                            x: .value("t", Date().addingTimeInterval(60)),
                            y: .value("°C", t60)
                        )
                        .foregroundStyle(.red.opacity(0.7))
                        .symbolSize(20)
                    }

                    // Línea de warning a 75 °C
                    RuleMark(y: .value("Estrés", 75.0))
                        .foregroundStyle(.orange.opacity(0.4))
                        .lineStyle(.init(lineWidth: 1, dash: [3, 3]))
                }
                .frame(height: 55)
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .stride(by: 10)) { val in
                        AxisValueLabel {
                            if let d = val.as(Double.self) {
                                Text("\(Int(d))°")
                                    .font(.system(size: 8))
                            }
                        }
                    }
                }
            }

            // Fila de métricas
            HStack(spacing: 10) {
                if let t30 = forecast.temp30s {
                    forecastBadge(
                        label: "en 30 s".localized,
                        value: "\(Int(t30))°C",
                        color: t30 > 80 ? .red : t30 > 65 ? .orange : .green
                    )
                }
                if let t60 = forecast.temp60s {
                    forecastBadge(
                        label: "en 60 s".localized,
                        value: "\(Int(t60))°C",
                        color: t60 > 80 ? .red : t60 > 65 ? .orange : .green
                    )
                }
                if let secs = forecast.secondsToWarning {
                    forecastBadge(
                        label: "hasta 75 °C".localized,
                        value: secs < 120 ? "\(Int(secs)) s" : ">2 min",
                        color: secs < 30 ? .red : secs < 60 ? .orange : .yellow
                    )
                }
                Spacer()
                // Pendiente por minuto
                if forecast.slopePerMinute != 0 {
                    Text("\(forecast.slopePerMinute > 0 ? "+" : "")\(String(format: "%.1f°/min", forecast.slopePerMinute))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(forecast.slopePerMinute > 2 ? .red :
                                         forecast.slopePerMinute > 0 ? .orange : .green)
                }
            }

            // Alerta si hay throttle inminente
            if forecast.isThermalAlertImminent {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).font(.caption)
                    Text("Temperatura de estrés inminente — ventiladores acelerando".localized)
                        .font(.caption).foregroundStyle(.red)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(10)
        // Removed background, wrapped in GroupBox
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
        case .rapidRising: return .red
        case .rising:      return .orange
        case .stable:      return .secondary
        case .cooling:     return .green
        }
    }

    private func forecastBadge(label: String, value: String, color: Color) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(color)
            Text(label)
                .font(.system(size: 9)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
    }
}
