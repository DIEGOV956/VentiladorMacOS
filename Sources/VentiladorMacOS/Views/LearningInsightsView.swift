// LearningInsightsView.swift
// Dashboard transparente del motor estadístico de aprendizaje local.
//
// Muestra:
//   · Estadísticas globales (apps perfiladas, sesiones analizadas)
//   · Predicción activa en tiempo real
//   · Rendimiento del controlador PID (score, eventos, ganancias aprendidas)
//   · Lista expandible de perfiles térmicos por app con métricas detalladas
//   · Gráfico de barras de patrón horario por app
//   · Control para resetear perfiles individuales o todos

import SwiftUI

// MARK: - Vista Principal

struct LearningInsightsView: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var engine: AdaptiveLearningEngine
    @State private var showResetAllAlert = false
    @ObservedObject private var langManager = LanguageManager.shared

    private var intelligentExplanation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Cómo decide Inteligente".localized, systemImage: "brain.head.profile")
                .font(.headline)
            Text("Combina temperaturas, tendencia y carga de las apps con lo aprendido en este Mac para anticipar calor. Las protecciones térmicas tienen prioridad.".localized)
                .font(.callout)
            Text("El cálculo térmico usa Accelerate. El resumen opcional de Apple Intelligence explica las métricas; no decide la velocidad de los ventiladores.".localized)
                .font(.caption)
                .foregroundStyle(AppPalette.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var modelMaturity: Double {
        ProfileEditingPolicy.clamped(engine.modelConfidence, to: 0...1, fallback: 0)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                headerCard
                persistenceHealthCard
                intelligentExplanation
                if engine.learningActivity.isObserving {
                    activeObservationCard
                }
                if let pred = engine.activePrediction, pred.shouldActNow {
                    activePredictionCard(pred)
                }
                NativeLearningToolsView(engine: engine)
                DisclosureGroup("Detalles técnicos del aprendizaje".localized) {
                    VStack(spacing: 14) {
                        neuralBrainCard
                        modelTransparencyCard
                        pidPerformanceCard
                    }
                    .padding(.top, 10)
                }
                .font(.body)
                if engine.sortedProfiles.isEmpty {
                    emptyStateCard
                } else {
                    learnedProfilesList
                }
            }
            .padding(16)
        }
        .background(AppPalette.canvas)
        .tint(theme.accent)
        .alert("Resetear aprendizaje local".localized, isPresented: $showResetAllAlert) {
            Button("Cancelar".localized, role: .cancel) {}
            Button("Resetear todo".localized, role: .destructive) { engine.resetAll() }
        } message: {
            Text("Se eliminarán los perfiles observados, la regresión online y el historial PID. El motor comenzará a aprender desde cero. Esta acción no se puede deshacer.".localized)
        }
    }

    private var persistenceHealthCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Memoria del aprendizaje".localized, systemImage: "externaldrive.badge.checkmark")
                    .symbolRenderingMode(.hierarchical)
                    .font(.caption.bold())
                Spacer()
                Label(
                    engine.persistenceIssue == nil ? "Protegida".localized : "Revisar".localized,
                    systemImage: engine.persistenceIssue == nil ? "checkmark.shield.fill" : "exclamationmark.triangle.fill"
                )
                .symbolRenderingMode(.hierarchical)
                .font(.caption.weight(.semibold))
                .foregroundStyle(engine.persistenceIssue == nil ? AppPalette.successText : AppPalette.warningText)
            }

            HStack(spacing: 14) {
                if let savedAt = engine.lastSavedAt {
                    Label("Guardado %@".localized(savedAt.formatted(date: .abbreviated, time: .shortened)), systemImage: "clock")
                        .symbolRenderingMode(.hierarchical)
                } else {
                    Label("Se guardará con la primera muestra".localized, systemImage: "hourglass")
                        .symbolRenderingMode(.hierarchical)
                }
                Label(
                    engine.hasLearningBackup ? "Copia de seguridad disponible".localized : "Preparando copia de seguridad".localized,
                    systemImage: engine.hasLearningBackup ? "doc.on.doc.fill" : "doc.badge.clock"
                )
                .symbolRenderingMode(.hierarchical)
            }
            .font(.caption)
            .foregroundStyle(AppPalette.secondaryText)

            if let issue = engine.persistenceIssue {
                Text(issue.localized)
                    .font(.caption2)
                    .foregroundStyle(AppPalette.warningText)
            } else {
                Text("Los perfiles, la regresión y el ajuste PID se validan antes de cargar y conservan automáticamente una generación anterior.".localized)
                    .font(.caption2)
                    .foregroundStyle(AppPalette.secondaryText)
            }
        }
        .padding(12)
        .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AppPalette.separator, lineWidth: 0.8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Estado de persistencia del aprendizaje".localized)
    }

    private var activeObservationCard: some View {
        let activity = engine.learningActivity
        let names = activity.appNames.joined(separator: " + ")
        let elapsedMinutes = max((activity.longestObservationDuration / 60).safeInt, 0)
        let remainingMinutes = max(ceil(activity.secondsUntilNextCheckpoint / 60).safeInt, 1)
        let progress = ProfileEditingPolicy.clamped(activity.progressToNextCheckpoint, to: 0...1, fallback: 0)

        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Aprendiendo ahora".localized, systemImage: "waveform.path.ecg")
                    .symbolRenderingMode(.hierarchical)
                    .font(.caption.bold())
                    .foregroundStyle(theme.accent)
                Spacer()
                Text("%d %%".localized((progress * 100).safeInt))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(theme.accent)
            }

            Text(names)
                .font(.system(size: 13, weight: .semibold))

            ProgressView(value: progress)
                .tint(theme.accent)

            Text("%d min observados · guardará una muestra continua en %d min".localized(
                elapsedMinutes,
                remainingMinutes
            ))
                .font(.caption)
                .foregroundStyle(AppPalette.secondaryText)

            Text("Si la carga termina antes, la observación se guarda desde los 15 segundos. Durante usos largos el modelo consolida una muestra cada cinco minutos y continúa aprendiendo.".localized)
                .font(.caption2)
                .foregroundStyle(AppPalette.secondaryText)
        }
        .padding(14)
        .background(
            AppPalette.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AppPalette.separator, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Observación térmica activa".localized)
    }

    // MARK: - Tarjeta de Encabezado

    private var headerCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "brain.head.profile")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Motor inteligente local".localized)
                    .font(.system(size: 15, weight: .bold, design: .default))
                let appCount  = engine.profiledAppCount
                let sessCount = engine.totalSessionsLearned
                if langManager.currentLanguage == .en {
                    Text("\(appCount) profiled app\(appCount == 1 ? "" : "s") · \(sessCount) real observation\(sessCount == 1 ? "" : "s")")
                        .font(.system(size: 12))
                        .foregroundStyle(AppPalette.secondaryText)
                } else {
                    Text("\(appCount) app\(appCount == 1 ? "" : "s") perfiladas · \(sessCount) observaciones reales")
                        .font(.system(size: 12))
                        .foregroundStyle(AppPalette.secondaryText)
                }
            }

            Spacer()

            Toggle("", isOn: $engine.isEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel("Aprendizaje adaptativo".localized)
                .accessibilityValue(engine.isEnabled ? "Activado".localized : "Desactivado".localized)
                .accessibilityHint("Activa o desactiva la recolección de métricas térmicas locales".localized)
                .help("Activar o desactivar el aprendizaje adaptativo local".localized)
        }
        .padding(14)
        .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var neuralBrainCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Red Neuronal Térmica On-Device (IA)".localized, systemImage: "brain.filled.head.profile")
                    .symbolRenderingMode(.hierarchical)
                    .font(.caption.bold())
                    .foregroundStyle(theme.accent)
                Spacer()
                Text("%d %% Progreso de muestras IA".localized(engine.neuralConfidencePercent))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(theme.accent)
            }

            if let workload = engine.neuralBrain.currentWorkload {
                HStack(spacing: 8) {
                    Image(systemName: workload.category.icon)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(theme.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(workload.category.rawValue)
                            .font(.system(size: 12, weight: .bold))
                        Text(workload.reason)
                            .font(.system(size: 10.5))
                            .foregroundStyle(AppPalette.secondaryText)
                    }
                    Spacer()
                    Text("Auto-Detectado".localized)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.subtleFill, in: Capsule())
                        .foregroundStyle(theme.accent)
                }
                .padding(10)
                .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            HStack {
                Label("%d pasadas neuronales".localized(engine.neuralBrain.neuralNetwork.trainingSampleCount), systemImage: "network")
                    .symbolRenderingMode(.hierarchical)
                Spacer()
                Label("RMSE acumulado: %@".localized(engine.neuralBrain.rmseDisplay), systemImage: "target")
                    .symbolRenderingMode(.hierarchical)
            }
            .font(.caption)
            .foregroundStyle(AppPalette.secondaryText)

            Text("Confianza por error: %d %%".localized(engine.neuralValidatedConfidencePercent))
                .font(.caption.monospacedDigit())
                .foregroundStyle(AppPalette.secondaryText)
                .help("Combina madurez y error acumulado antes de aprender cada muestra; es un indicador orientativo, no una probabilidad de acierto.".localized)

            Text("Perceptrón multicapa (MLP) con activación GELU entrenado localmente. Modela patrones térmicos y acoplamiento CPU/GPU en tiempo real sin nube ni telemetría.".localized)
                .font(.caption2)
                .foregroundStyle(AppPalette.secondaryText)
        }
        .padding(14)
        .background(
            AppPalette.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AppPalette.separator, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Red neuronal térmica on-device".localized)
    }

    private var modelTransparencyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Regresión online explicable".localized, systemImage: "function")
                    .symbolRenderingMode(.hierarchical)
                    .font(.caption.bold())
                Spacer()
                if langManager.currentLanguage == .en {
                    Text("\((modelMaturity * 100).safeInt)% maturity")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(theme.accent)
                } else {
                    Text("\((modelMaturity * 100).safeInt) % de madurez")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(theme.accent)
                }
            }

            ProgressView(value: modelMaturity)
                .tint(theme.accent)

            HStack {
                if langManager.currentLanguage == .en {
                    Label("\(engine.modelSampleCount) samples trained", systemImage: "chart.dots.scatter")
                        .symbolRenderingMode(.hierarchical)
                } else {
                    Label("\(engine.modelSampleCount) muestras entrenadas", systemImage: "chart.dots.scatter")
                        .symbolRenderingMode(.hierarchical)
                }
                Spacer()
                if let error = engine.modelRMSECelsius {
                    Label("Error RMSE %@ °C".localized(String(format: "%.1f", error)), systemImage: "scope")
                        .symbolRenderingMode(.hierarchical)
                } else {
                    Label("Esperando sesiones".localized, systemImage: "hourglass")
                        .symbolRenderingMode(.hierarchical)
                }
            }
            .font(.caption)
            .foregroundStyle(AppPalette.secondaryText)

            if let mae = engine.modelMAECelsius, let bias = engine.modelBiasCelsius {
                HStack {
                    Label("MAE %@ °C".localized(String(format: "%.1f", mae)), systemImage: "ruler")
                        .symbolRenderingMode(.hierarchical)
                    Spacer()
                    Label("Sesgo %@ °C".localized(String(format: "%+.1f", bias)), systemImage: "arrow.left.and.right")
                        .symbolRenderingMode(.hierarchical)
                    Spacer()
                    Label("Validada %@".localized(engine.modelValidatedConfidence.formatted(.percent.precision(.fractionLength(0)))), systemImage: "checkmark.seal")
                        .symbolRenderingMode(.hierarchical)
                }
                .font(.caption)
                .foregroundStyle(AppPalette.secondaryText)
            }

            Text("Validación prequential: primero predice cada sesión y solo después aprende de su resultado. Combina temperatura inicial, carga CPU, duración y hora; no usa perfiles descargados, nube ni IA generativa.".localized)
                .font(.caption)
                .foregroundStyle(AppPalette.secondaryText)
        }
        .padding(14)
        .background(
            AppPalette.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AppPalette.separator, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Regresión online y transparencia de modelo".localized)
    }

    // MARK: - Tarjeta de Predicción Activa

    private func activePredictionCard(_ pred: ThermalPrediction) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "wand.and.stars.inverse")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 26))
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Predicción activa".localized)
                        .font(.caption.bold())
                        .foregroundStyle(AppPalette.secondaryText)
                    Spacer()
                    Text(pred.confidenceLabel.localized)
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(theme.subtleFill, in: Capsule())
                        .foregroundStyle(theme.accent)
                }
                Text("\(pred.appName) → Pre-ramp a \((pred.recommendedPreRampRPM).safeInt) RPM")
                    .font(.system(size: 13, weight: .semibold))
                HStack(spacing: 8) {
                    Label("\((pred.expectedPeakTemp).safeInt)°C \("esperado".localized)",
                          systemImage: "thermometer.high")
                        .symbolRenderingMode(.hierarchical)
                    Text("·")
                    Label("Ventana de %ds".localized((pred.predictionHorizon).safeInt),
                          systemImage: "clock")
                        .symbolRenderingMode(.hierarchical)
                }
                .font(.caption)
                .foregroundStyle(AppPalette.secondaryText)
                if pred.isComboEffect, let partner = pred.comboPartnerName {
                    Label("Efecto combinado con %@".localized(partner),
                          systemImage: "link")
                        .symbolRenderingMode(.hierarchical)
                        .font(.caption)
                        .foregroundStyle(AppPalette.secondaryText)
                }
                Text(pred.explanation.localized)
                    .font(.caption2)
                    .foregroundStyle(AppPalette.secondaryText)
            }
        }
        .padding(14)
        .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AppPalette.separator, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Predicción activa para %@".localized(pred.appName))
    }

    // MARK: - Tarjeta Rendimiento PID

    private var pidPerformanceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Rendimiento del Controlador PID".localized)
                .font(.caption.bold())
                .foregroundStyle(AppPalette.secondaryText)

            HStack(alignment: .top, spacing: 14) {
                // Indicador circular de score
                let score = ProfileEditingPolicy.clamped(engine.pidTracker.performanceScore, to: 0...1, fallback: 0)
                let color = AppPalette.textColor(for: engine.pidTracker.statusColor)
                let hasSufficientData = engine.pidTracker.hasSufficientData
                VStack(spacing: 4) {
                    ZStack {
                        Circle()
                            .stroke(color.opacity(0.15), lineWidth: 6)
                            .frame(width: 62, height: 62)
                        Circle()
                            .trim(from: 0, to: hasSufficientData ? score : 0)
                            .stroke(color,
                                    style: StrokeStyle(lineWidth: 6, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 62, height: 62)
                        Text(hasSufficientData ? "\((score * 100).safeInt)%" : "—")
                            .font(.system(size: 15, weight: .semibold, design: .default))
                            .foregroundStyle(AppPalette.textColor(for: color))
                    }
                    Text(engine.pidTracker.statusDescription.localized)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(AppPalette.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(width: 72)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Puntuación de rendimiento PID".localized)
                .accessibilityValue(hasSufficientData ? "\((score * 100).safeInt)%" : "Sin datos suficientes".localized)

                // Eventos registrados
                VStack(alignment: .leading, spacing: 5) {
                    pidEventRow(icon: "arrow.up.circle.fill", color: AppPalette.warningText,
                                count: engine.pidTracker.undershotCycles,
                                label: "Refrigeración insuficiente (temp > 85°C)".localized)
                    pidEventRow(icon: "arrow.down.circle.fill", color: AppPalette.secondaryText,
                                count: engine.pidTracker.overshotCycles,
                                label: "Ciclos sobreenfriando innecesariamente".localized)
                    pidEventRow(icon: "flame.fill", color: AppPalette.dangerText,
                                count: engine.pidTracker.criticalCycles,
                                label: "Eventos térmicos críticos (>92°C)".localized)
                    Text("\(engine.pidTracker.totalCycles) \("ciclos analizados en total".localized)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(AppPalette.secondaryText)
                        .padding(.top, 2)
                }

                Spacer()

                // Ganancias aprendidas
                VStack(alignment: .trailing, spacing: 3) {
                    Text("Ganancias aprendidas".localized)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(AppPalette.secondaryText)
                    pidGainBadge(label: "ΔKp", value: engine.pidTracker.kpBias)
                    pidGainBadge(label: "ΔKd", value: engine.pidTracker.kdBias)
                }
            }
        }
        .padding(14)
        .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - Lista de Perfiles Aprendidos

    private var learnedProfilesList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Perfiles Térmicos Aprendidos".localized)
                    .font(.caption.bold())
                    .foregroundStyle(AppPalette.secondaryText)
                Spacer()
                HStack(spacing: 12) {
                    Button {
                        engine.importFromFile()
                    } label: {
                        Label("Importar".localized, systemImage: "arrow.down.doc")
                            .symbolRenderingMode(.hierarchical)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Importa un archivo JSON de perfiles térmicos aprendidos".localized)
                    .accessibilityLabel("Importar perfiles aprendidos".localized)

                    Button {
                        engine.exportToFile()
                    } label: {
                        Label("Exportar".localized, systemImage: "arrow.up.doc")
                            .symbolRenderingMode(.hierarchical)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Exporta los perfiles térmicos y el modelo a un archivo JSON".localized)
                    .accessibilityLabel("Exportar perfiles aprendidos".localized)

                    Button(role: .destructive) {
                        showResetAllAlert = true
                    } label: {
                        Label("Resetear todo".localized, systemImage: "trash")
                            .symbolRenderingMode(.hierarchical)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(AppPalette.dangerText)
                    .help("Borra todos los perfiles aprendidos y reinicia el modelo".localized)
                    .accessibilityLabel("Resetear todos los perfiles aprendidos".localized)
                }
            }

            ForEach(engine.sortedProfiles) { profile in
                AppProfileRow(profile: profile) {
                    engine.resetProfile(bundleID: profile.id)
                }
            }
        }
    }

    // MARK: - Estado Vacío

    private var emptyStateCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "brain")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 48))
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            Text("Sin datos aprendidos aún".localized)
                .font(.headline)
                .foregroundStyle(AppPalette.secondaryText)
            Text("Activa el modo Inteligente y usa apps demandantes como Xcode, Blender, Final Cut o LM Studio. El modelo guarda una observación cuando termina la carga y, durante usos largos, cada cinco minutos. Tras tres observaciones podrá actuar con una confianza inicial verificable.".localized)
                .font(.caption)
                .foregroundStyle(AppPalette.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            Button {
                engine.importFromFile()
            } label: {
                Label("Importar".localized, systemImage: "arrow.down.doc")
                    .symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.bordered)
            .help("Importa un archivo JSON de perfiles térmicos aprendidos".localized)
            .accessibilityLabel("Importar perfiles aprendidos".localized)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - Helpers de subvistas

    private func pidEventRow(icon: String, color: Color,
                             count: Int, label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(count > 0 ? color : AppPalette.secondaryText)
                .font(.caption)
            Text("\(count)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(count > 0 ? AppPalette.textColor(for: color) : AppPalette.secondaryText)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(AppPalette.secondaryText)
        }
    }

    private func pidGainBadge(label: String, value: Double) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
            Text(String(format: "%+.4f", value))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(abs(value) > 0.001 ? theme.accent : AppPalette.secondaryText)
        }
    }
}

// MARK: - Fila Expandible de Perfil de App

struct AppProfileRow: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let profile: AppThermalProfile
    let onReset: () -> Void
    @State private var isExpanded = false
    @ObservedObject private var langManager = LanguageManager.shared

    var body: some View {
        VStack(spacing: 0) {

            // ── Cabecera colapsada ─────────────────────────────────────
            Button {
                withAnimation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.08)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    // Insignia con inicial del app
                    ZStack {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(theme.subtleFill)
                            .frame(width: 36, height: 36)
                        Text(String(profile.displayName.prefix(2)).uppercased())
                            .font(.system(size: 11, weight: .bold, design: .default))
                            .foregroundStyle(theme.accent)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(profile.displayName)
                                .font(.system(size: 13, weight: .semibold))
                            ConfidenceBadge(confidence: profile.confidence)
                        }
                        Text("Pico: %@  ·  Pre-ramp: %d RPM  ·  aprendido %d×".localized(
                            String(format: "%.0f°C", profile.avgPeakTemp),
                            (profile.recommendedPreRampRPM).safeInt,
                            profile.observationCount
                        ))
                            .font(.caption)
                            .foregroundStyle(AppPalette.secondaryText)
                    }

                    Spacer()

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .symbolRenderingMode(.hierarchical)
                        .font(.caption2)
                        .foregroundStyle(AppPalette.secondaryText)
                        .accessibilityHidden(true)
                }
                .padding(10)
                .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("%@, perfil térmico".localized(profile.displayName))
            .accessibilityValue(isExpanded ? "Expandido".localized : "Colapsado".localized)
            .accessibilityHint("Haz clic para alternar detalles del perfil térmico".localized)

            // ── Detalle expandido ──────────────────────────────────────
            if isExpanded {
                Divider().padding(.horizontal, 10)

                VStack(alignment: .leading, spacing: 12) {

                    // Grid de métricas
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5),
                              spacing: 6) {
                        MetricTile(icon: "thermometer.high",
                                   value: "\(String(format: "%.1f°C", profile.avgPeakTemp))",
                                   label: "Temp pico".localized,
                                   color: profile.heatCategoryColor)
                        MetricTile(icon: "windshield.front.and.fluid.waves",
                                   value: "\((profile.avgRPMNeeded).safeInt) RPM",
                                   label: "RPM típico".localized,
                                   color: theme.accent)
                        MetricTile(icon: "cpu",
                                   value: "\(String(format: "%.0f%%", profile.avgCPUUsage * 100))",
                                   label: "Carga CPU".localized,
                                   color: theme.accent)
                        MetricTile(icon: "timer",
                                   value: "\((profile.avgTimeToHeat).safeInt)s",
                                   label: "Hasta calor".localized,
                                   color: theme.accent)
                        MetricTile(icon: "chart.line.uptrend.xyaxis",
                                   value: "\(String(format: "%.1f°/min", profile.avgHeatingRate))",
                                   label: "Tasa calent.".localized,
                                   color: theme.accent)
                    }

                    // Info de pre-ramp
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.fill")
                            .symbolRenderingMode(.hierarchical)
                            .font(.caption).foregroundStyle(theme.accent)
                        Text("Pre-ramp al abrir:".localized)
                            .font(.caption).foregroundStyle(AppPalette.secondaryText)
                        Text("\((profile.recommendedPreRampRPM).safeInt) RPM")
                            .font(.caption.weight(.semibold))
                        Text("(conf. \((profile.confidence * 100).safeInt)%)")
                            .font(.caption).foregroundStyle(AppPalette.secondaryText)
                    }

                    // Efectos combinados
                    if !profile.comboMultipliers.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Efectos combinados detectados:".localized)
                                .font(.caption.bold())
                                .foregroundStyle(AppPalette.secondaryText)
                            ForEach(
                                Array(profile.comboMultipliers.filter { $0.value.isFinite && $0.value >= 1 }).sorted { $0.value > $1.value },
                                id: \.key
                            ) { (id, mult) in
                                HStack(spacing: 5) {
                                    Image(systemName: "link.circle.fill")
                                        .symbolRenderingMode(.hierarchical)
                                        .font(.caption).foregroundStyle(AppPalette.secondaryText)
                                    Text("Con %@:".localized(id.components(separatedBy: ".").last ?? id))
                                        .font(.caption).foregroundStyle(AppPalette.secondaryText)
                                    Text("\(String(format: "+%.0f%%", (mult - 1) * 100)) \("más caliente".localized)")
                                        .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                                }
                            }
                        }
                    }

                    // Patrón horario (mini gráfico de barras)
                    let hourData = profile.heatingByHourOfDay.filter { (0..<24).contains($0.key) && $0.value.isFinite && $0.value >= 0 }
                    if !hourData.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Patrón horario de calentamiento:".localized)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(AppPalette.secondaryText)
                            HStack(alignment: .bottom, spacing: 2) {
                                ForEach(0..<24, id: \.self) { h in
                                    if let rate = hourData[h] {
                                        let maxR = hourData.values.max() ?? 1
                                        let norm = ProfileEditingPolicy.clamped(maxR > 0 ? rate / maxR : 0, to: 0...1, fallback: 0)
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .fill(theme.accent)
                                            .frame(maxWidth: .infinity)
                                            .frame(height: max(3, norm * 22))
                                            .help("Hora \(h):00 — \(String(format: "%.1f°C/min", rate))")
                                    } else {
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .fill(AppPalette.separator)
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 3)
                                    }
                                }
                            }
                            .frame(height: 26)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Patrón horario de calentamiento para %@".localized(profile.displayName))

                            HStack(spacing: 2) {
                                ForEach(0..<24, id: \.self) { hour in
                                    Text(hour == 0 || hour == 12 || hour == 23 ? "\(hour)h" : "")
                                        .fixedSize(horizontal: true, vertical: false)
                                        .frame(minWidth: 0, maxWidth: .infinity)
                                }
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(AppPalette.secondaryText)
                        }
                    }

                    // Pie: última vez visto + botón reset
                    HStack {
                        Image(systemName: "clock")
                            .symbolRenderingMode(.hierarchical)
                            .font(.caption2).foregroundStyle(AppPalette.secondaryText)
                        Text("Visto: %@".localized(profile.lastSeen.formatted(date: .abbreviated, time: .shortened)))
                            .font(.system(size: 10.5)).foregroundStyle(AppPalette.secondaryText)
                        Spacer()
                        Button(role: .destructive) {
                            withAnimation(reduceMotion ? nil : .default) { onReset() }
                        } label: {
                            Label("Borrar perfil".localized, systemImage: "trash")
                                .symbolRenderingMode(.hierarchical)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(AppPalette.dangerText)
                        .help("Elimina el perfil aprendido para esta aplicación".localized)
                        .accessibilityLabel("Borrar perfil aprendido para %@".localized(profile.displayName))
                    }
                }
                .padding(10)
            }
        }
        .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AppPalette.separator, lineWidth: 1)
        )
    }
}

// MARK: - Subcomponentes reutilizables

struct ConfidenceBadge: View {
    @Environment(\.appTheme) private var theme
    let confidence: Double
    @ObservedObject private var langManager = LanguageManager.shared

    private var displayConfidence: Double {
        ProfileEditingPolicy.clamped(confidence, to: 0...1, fallback: 0)
    }

    var label: String {
        switch displayConfidence {
        case ..<0.30: return "Aprendiendo".localized
        case 0.30..<0.60: return "Moderado".localized
        case 0.60..<0.90: return "Alto".localized
        default:          return "Experto".localized
        }
    }
    var color: Color {
        displayConfidence < 0.30 ? AppPalette.secondaryText : theme.accent
    }
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(label).font(.system(size: 10, weight: .semibold)).foregroundStyle(AppPalette.textColor(for: color))
        }
        .padding(.horizontal, 7).padding(.vertical, 2.5)
        .background(displayConfidence < 0.30 ? AppPalette.insetSurface : theme.subtleFill, in: Capsule())
    }
}

struct MetricTile: View {
    let icon: String
    let value: String
    let label: String
    let color: Color
    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 13))
                .foregroundStyle(AppPalette.textColor(for: color))
                .accessibilityHidden(true)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .default))
                .monospacedDigit()
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(AppPalette.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(AppPalette.insetSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}
