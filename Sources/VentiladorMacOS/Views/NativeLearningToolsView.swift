import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Recent prediction outcomes are separate from the training error displayed
/// by the existing model card. Optional inference runs only on an explicit tap.
struct NativeLearningToolsView: View {
    @ObservedObject var engine: AdaptiveLearningEngine
    @ObservedObject private var language = LanguageManager.shared
    @State private var days = 1
    @State private var powerFilter = 0
    @State private var summary: LearningSummaryReport?
    @State private var benchmark: CoreAIShadowBenchmarkReport?
    @State private var work: Task<Void, Never>?
    @State private var workID: UUID?
    @State private var workDescription = ""
    @State private var message: String?
    @State private var exportDocument: EvaluationExportDocument?
    @State private var isExporting = false
    @State private var summaryService = LearningSummaryService()
    @State private var benchmarkService = CoreAIShadowBenchmarkService()

    private var window: ThermalEvaluationWindowMetrics {
        days == 1 ? engine.evaluationSnapshot.last24Hours : engine.evaluationSnapshot.last7Days
    }

    private var metrics: ThermalEvaluationModelMetrics {
        switch powerFilter {
        case 1: window.onBattery
        case 2: window.onExternalPower
        default: window.overall
        }
    }

    private var primaryMetrics: ThermalEvaluationErrorMetrics {
        metrics.combined.sampleCount > 0 ? metrics.combined : metrics.neural
    }

    private var primaryBaseline: ThermalEvaluationErrorMetrics {
        metrics.combined.sampleCount > 0
            ? metrics.combinedCurrentTemperatureBaseline : metrics.currentTemperatureBaseline
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            periodPicker; Spacer(); powerPicker
                        }
                        VStack(alignment: .leading) {
                            periodPicker; powerPicker
                        }
                    }
                    if primaryMetrics.sampleCount > 0 {
                        Text(
                            (metrics.combined.sampleCount > 0 ? "Predicción de Inteligente" : "Red neuronal").localized
                        )
                        .font(.caption.weight(.semibold))
                        HStack(spacing: 24) {
                            metric("Predicciones evaluadas", value: String(primaryMetrics.sampleCount))
                            metric("Error medio", value: celsius(primaryMetrics.meanAbsoluteErrorCelsius))
                        }
                        if let baseline = primaryBaseline.meanAbsoluteErrorCelsius {
                            Text("Error de referencia: %@".localized(celsius(baseline)))
                                .font(.caption)
                                .foregroundStyle(AppPalette.secondaryText)
                        }
                    } else {
                        Label("Esperando predicciones completas".localized, systemImage: "clock")
                            .font(.body.weight(.medium))
                        Text(
                            "Cada predicción necesita cinco minutos de lecturas continuas para evaluar su resultado."
                                .localized
                        )
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                    }
                    if metrics.neural.sampleCount > 0 {
                        DisclosureGroup("Comparar predicciones".localized) {
                            comparisonTable
                                .padding(.top, 6)
                        }
                    }
                    Text(
                        "Todas las fuentes: %d pendientes · %d descartadas".localized(
                            window.pendingCount, window.discardedCount)
                    )
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
                    DisclosureGroup("Cómo se calcula".localized) {
                        VStack(alignment: .leading, spacing: 6) {
                            if metrics.combined.sampleCount > 0 {
                                Text(
                                    "RMSE reciente: %@".localized(celsius(metrics.combined.rootMeanSquaredErrorCelsius))
                                )
                            }
                            Text(
                                "Se compara la predicción guardada con el máximo observado en los siguientes cinco minutos. Los huecos y cambios de alimentación invalidan la ventana."
                                    .localized)
                            Text(
                                "La referencia supone que la temperatura actual se mantiene. Un error menor indica mejor predicción; no demuestra mejor refrigeración."
                                    .localized)
                            if let coverage = metrics.combined.meanCoverage {
                                Text("Cobertura media: %d %%".localized((coverage * 100).safeInt))
                            }
                            if metrics.neural.sampleCount > 0 {
                                Text(
                                    "RMSE neuronal reciente: %@".localized(
                                        celsius(metrics.neural.rootMeanSquaredErrorCelsius)))
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                        .padding(.top, 6)
                    }
                    HStack {
                        Button("Actualizar evaluación".localized) {
                            beginWork("Actualizando evaluación…".localized) {
                                await engine.refreshEvaluation()
                            }
                        }
                        Button("Exportar evaluación…".localized) {
                            beginWork("Preparando exportación…".localized) {
                                do {
                                    let data = try await engine.exportEvaluationJSON()
                                    try Task.checkCancellation()
                                    exportDocument = EvaluationExportDocument(data: data)
                                    isExporting = true
                                } catch is CancellationError {
                                } catch {
                                    message = "No se pudo exportar la evaluación.".localized
                                }
                            }
                        }
                    }
                    .disabled(workID != nil)
                    if let issue = engine.evaluationSnapshot.storageIssue {
                        Label(issue.localized, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(AppPalette.warningText)
                    }
                }
                .padding(6)
            } label: {
                Label("Evaluación de predicciones".localized, systemImage: "checkmark.seal")
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    Text(
                        "Un resumen de las métricas guardadas, disponible también cuando Apple Intelligence está desactivado."
                            .localized
                    )
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
                    HStack {
                        Button("Resumir aprendizaje".localized) {
                            let input = LearningSummaryInput(
                                observationCount: engine.totalSessionsLearned,
                                learnedApplicationCount: engine.profiledAppCount,
                                neuralTrainingCount: engine.neuralBrain.neuralNetwork.trainingSampleCount,
                                cumulativeRMSECelsius: engine.neuralBrain.neuralNetwork.meanSquaredError.squareRoot()
                                    * 100,
                                recentRMSECelsius: metrics.combined.rootMeanSquaredErrorCelsius,
                                validatedConfidence: engine.neuralBrain.neuralNetwork.validatedConfidence,
                                language: language.currentLanguage == .es ? .spanish : .english
                            )
                            beginWork("Preparando resumen local…".localized) {
                                do {
                                    let result = try await summaryService.summarize(
                                        input, preferAI: permitsOptionalModelWork)
                                    try Task.checkCancellation()
                                    summary = result
                                } catch is CancellationError {
                                } catch {
                                    message = "No se pudo preparar el resumen.".localized
                                }
                            }
                        }
                        .disabled(workID != nil)
                        if let summary {
                            Button("Copiar resumen".localized) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(
                                    summary.sentences.joined(separator: "\n"), forType: .string)
                            }
                        }
                    }
                    if let summary {
                        Label(
                            summary.source == .foundationModels
                                ? "Organizado con Apple Intelligence".localized : "Resumen de métricas".localized,
                            systemImage: summary.source == .foundationModels ? "sparkles" : "doc.text"
                        )
                        .font(.caption.weight(.semibold))
                        ForEach(Array(summary.sentences.enumerated()), id: \.offset) { _, sentence in
                            Text(sentence).font(.body).textSelection(.enabled)
                        }
                        if summary.source == .deterministic {
                            Text(availabilityDescription(summary.availability))
                                .font(.caption)
                                .foregroundStyle(AppPalette.secondaryText)
                        }
                    }
                    DisclosureGroup("Avanzado: comparar motores locales".localized) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(
                                "Compara una copia del modelo con Core AI. La prueba comprueba equivalencia numérica y mide latencia sin cambiar el aprendizaje."
                                    .localized
                            )
                            .font(.caption)
                            .foregroundStyle(AppPalette.secondaryText)
                            Button("Ejecutar comparación".localized) {
                                guard permitsOptionalModelWork else {
                                    message =
                                        "La comparación se aplaza durante ahorro de energía o presión térmica."
                                        .localized
                                    return
                                }
                                let network = engine.neuralBrain.neuralNetwork
                                beginWork("Comparando inferencia local…".localized) {
                                    do {
                                        let result = try await benchmarkService.benchmark(network: network)
                                        try Task.checkCancellation()
                                        benchmark = result
                                    } catch is CancellationError {
                                    } catch {
                                        message = "No se pudo completar la comparación.".localized
                                    }
                                }
                            }
                            .disabled(workID != nil)
                            if let benchmark {
                                Text(
                                    benchmark.status == .compared
                                        ? "Comparación completada".localized
                                        : "Core AI no completó una comparación válida.".localized
                                )
                                .font(.body.weight(.medium))
                                Text(
                                    "Accelerate: %@ µs por inferencia".localized(
                                        decimal(benchmark.baseline.medianMicrosecondsPerInference)))
                                if let candidate = benchmark.candidate {
                                    Text(
                                        "Core AI: %@ µs por inferencia".localized(
                                            decimal(candidate.medianMicrosecondsPerInference)))
                                }
                                if let difference = benchmark.maximumAbsoluteErrorCelsius {
                                    Text("Diferencia máxima: %@ °C".localized(decimal(difference)))
                                }
                                Text(
                                    "Unidades disponibles: %@".localized(
                                        benchmark.availableComputeUnits.joined(separator: ", ")))
                                Text(
                                    "El dispositivo de ejecución y el consumo energético no están verificados por esta medición."
                                        .localized
                                )
                                .foregroundStyle(AppPalette.secondaryText)
                            }
                        }
                        .font(.caption)
                        .padding(.top, 8)
                    }
                }
                .padding(6)
            } label: {
                Label("Informe local".localized, systemImage: "doc.text.magnifyingglass")
            }

            if workID != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(workDescription).font(.caption)
                    Spacer()
                    Button("Cancelar".localized) { cancelWork() }
                }
            }
            if let message { Text(message).font(.caption).foregroundStyle(AppPalette.secondaryText) }
        }
        .task { await engine.refreshEvaluation() }
        .onDisappear { cancelWork() }
        .onChange(of: days) { _, _ in
            cancelWork(); summary = nil
        }
        .onChange(of: powerFilter) { _, _ in
            cancelWork(); summary = nil
        }
        .onChange(of: language.currentLanguage) { _, _ in
            cancelWork(); summary = nil
        }
        .fileExporter(
            isPresented: $isExporting,
            document: exportDocument,
            contentType: .json,
            defaultFilename: "Ventilador-Evaluacion"
        ) { result in
            switch result {
            case .success: message = "Evaluación exportada.".localized
            case .failure: message = "No se pudo exportar la evaluación.".localized
            }
        }
    }

    private var comparisonTable: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Modelo".localized)
                    Text("Error medio".localized)
                    Text("Referencia".localized)
                    Text("Ventanas".localized)
                }
                .font(.caption.weight(.semibold))
                if metrics.combined.sampleCount > 0 {
                    comparisonRow(
                        "Predicción de Inteligente", model: metrics.combined,
                        baseline: metrics.combinedCurrentTemperatureBaseline)
                }
                comparisonRow("Red neuronal", model: metrics.neural, baseline: metrics.currentTemperatureBaseline)
            }
            Text(
                "Cada fila usa su referencia en las mismas ventanas. Las filas pueden tener distinta cantidad de muestras."
                    .localized
            )
            .foregroundStyle(AppPalette.secondaryText)
        }
        .font(.caption)
    }

    private func comparisonRow(
        _ title: String, model: ThermalEvaluationErrorMetrics, baseline: ThermalEvaluationErrorMetrics
    ) -> some View {
        GridRow {
            Text(title.localized)
            Text(celsius(model.meanAbsoluteErrorCelsius)).monospacedDigit()
            Text(celsius(baseline.meanAbsoluteErrorCelsius)).monospacedDigit()
            Text(String(model.sampleCount)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var periodPicker: some View {
        Picker("Período de evaluación".localized, selection: $days) {
            Text("24 horas".localized).tag(1)
            Text("7 días".localized).tag(7)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 250)
    }

    private var powerPicker: some View {
        Picker("Alimentación".localized, selection: $powerFilter) {
            Text("Todas".localized).tag(0)
            Text("Batería".localized).tag(1)
            Text("Corriente".localized).tag(2)
        }
        .fixedSize()
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.title3.monospacedDigit().weight(.semibold))
            Text(title.localized).font(.caption).foregroundStyle(AppPalette.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private func decimal(_ value: Double) -> String { value.isFinite ? String(format: "%.2f", value) : "—" }
    private func celsius(_ value: Double?) -> String { value.map { decimal($0) + " °C" } ?? "—" }

    private var permitsOptionalModelWork: Bool {
        let process = ProcessInfo.processInfo
        return !process.isLowPowerModeEnabled && (process.thermalState == .nominal || process.thermalState == .fair)
    }

    private func beginWork(_ description: String, operation: @escaping @MainActor () async -> Void) {
        guard workID == nil else { return }
        let identifier = UUID()
        workID = identifier
        workDescription = description
        message = nil
        work = Task { @MainActor in
            await operation()
            if workID == identifier { work = nil; workID = nil }
        }
    }

    private func cancelWork() { work?.cancel(); work = nil; workID = nil }

    private func availabilityDescription(_ availability: LearningSummaryAvailability) -> String {
        switch availability {
        case .available: "Resumen preparado a partir de cifras guardadas.".localized
        case .appleIntelligenceNotEnabled:
            "Apple Intelligence está desactivado; se muestra el resumen de métricas.".localized
        case .modelNotReady: "El modelo de Apple Intelligence todavía no está disponible.".localized
        case .deviceNotEligible: "Este Mac usa el resumen de métricas.".localized
        case .unsupportedLanguage: "El idioma usa el resumen de métricas.".localized
        case .unavailable: "Apple Intelligence no está disponible; se muestra el resumen de métricas.".localized
        }
    }
}

private struct EvaluationExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
