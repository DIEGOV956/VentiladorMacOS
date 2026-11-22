import SwiftUI

/// All examples are view state: the tour cannot write RPM or change preferences.
struct WelcomeHelloView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var language = LanguageManager.shared
    @State private var step: WelcomeTourStep = .menuBar
    @State private var exampleMode = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Label("Conoce Ventilador".localized, systemImage: "fan").font(.headline)
                Spacer()
                Text("Paso %d de %d".localized(step.rawValue + 1, WelcomeTourStep.allCases.count))
                    .font(.subheadline.monospacedDigit()).foregroundStyle(AppPalette.secondaryText)
            }
            ProgressView(value: Double(step.rawValue + 1), total: Double(WelcomeTourStep.allCases.count))
                .tint(theme.accent).accessibilityLabel("Progreso del recorrido".localized)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Image(systemName: step.symbol)
                        .font(.system(size: 42, weight: .medium))
                        .symbolRenderingMode(.hierarchical).foregroundStyle(theme.accent).accessibilityHidden(true)
                    Text(step.title.localized).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text(step.explanation.localized).font(.body)
                        .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
                    detail
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
            }
            .frame(maxHeight: .infinity)
            Divider()
            HStack {
                Button("Omitir recorrido".localized, action: finish).keyboardShortcut(.cancelAction)
                Spacer()
                if step != .menuBar {
                    Button("Atrás".localized) { step = WelcomeTourStep(rawValue: step.rawValue - 1) ?? .menuBar }
                }
                Button(step == .diagnostics ? "Listo".localized : "Siguiente".localized) {
                    if step == .diagnostics {
                        finish()
                    } else {
                        step = WelcomeTourStep(rawValue: step.rawValue + 1) ?? .diagnostics
                    }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(26).frame(width: 580, height: 570).background(AppPalette.canvas).tint(theme.accent)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: step)
    }

    @ViewBuilder
    private var detail: some View {
        switch step {
        case .menuBar:
            VStack(alignment: .leading, spacing: 12) {
                Label("Temperatura · RPM · Modo".localized, systemImage: "fan").font(.headline)
                Text(
                    "Usa Abrir panel para ver sensores, historial y aprendizaje. Al iniciar sesión, la app permanece en la barra de menús."
                        .localized
                )
                .foregroundStyle(AppPalette.secondaryText)
            }.tourInset()
        case .modes:
            VStack(alignment: .leading, spacing: 12) {
                Picker("Ejemplo de modo".localized, selection: $exampleMode) {
                    Text("Automático".localized).tag(0)
                    Text("Inteligente".localized).tag(1)
                    Text("Manual".localized).tag(2)
                }.pickerStyle(.segmented).controlSize(.large)
                Text(modeExplanation.localized).fixedSize(horizontal: false, vertical: true)
                Text("Ejemplo del recorrido; no aplica cambios.".localized)
                    .font(.caption).foregroundStyle(AppPalette.secondaryText)
            }.tourInset()
        case .temperature:
            VStack(alignment: .leading, spacing: 12) {
                Label("Máxima: protege ante un punto caliente.".localized, systemImage: "thermometer.high")
                Label(
                    "Compuesta: ayuda a leer la evolución general.".localized, systemImage: "chart.line.uptrend.xyaxis")
                Text(
                    "CPU y GPU indican de dónde viene una lectura. Elegir una fuente para la respuesta no asigna físicamente un ventilador a ese componente. Puedes conservar la opción recomendada."
                        .localized
                )
                .font(.callout).foregroundStyle(AppPalette.secondaryText)
            }.tourInset()
        case .learning:
            VStack(alignment: .leading, spacing: 12) {
                Label("Más silencio ↔ Más refrigeración".localized, systemImage: "slider.horizontal.3").font(.headline)
                Text(
                    "En Ajustes puedes cambiar ese equilibrio. Las protecciones térmicas siguen teniendo prioridad."
                        .localized)
                Text(
                    "Los informes muestran lo aprendido. El resumen opcional con Apple Intelligence explica las métricas; no decide las RPM."
                        .localized
                )
                .font(.callout).foregroundStyle(AppPalette.secondaryText)
            }.tourInset()
        case .diagnostics:
            VStack(alignment: .leading, spacing: 12) {
                Label("Haz la prueba cuando puedas escuchar el equipo.".localized, systemImage: "ear")
                Label("Puedes cancelarla en cualquier momento.".localized, systemImage: "stop.circle")
                Text(
                    "La prueba comprueba respuesta de RPM; no mide desgaste ni sustituye Diagnóstico Apple. Puedes repetir este recorrido desde Ayuda o Ajustes."
                        .localized
                )
                .font(.callout).foregroundStyle(AppPalette.secondaryText)
            }.tourInset()
        }
    }

    private var modeExplanation: String {
        switch exampleMode {
        case 1:
            "Ventilador adapta la velocidad al calor y la carga. Puede mantener los ventiladores girando al mínimo físico, incluso con el Mac fresco."
        case 2:
            "Tú eliges una velocidad o curva dentro del rango del equipo. Cambia a Automático para devolver la regulación a macOS."
        default:
            "macOS decide la velocidad y puede parar los ventiladores cuando lo considera adecuado. Ventilador sigue mostrando las lecturas."
        }
    }

    private func finish() {
        WelcomeTourPolicy.complete()
        dismiss()
    }
}

private extension View {
    func tourInset() -> some View {
        self.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 14))
    }
}
