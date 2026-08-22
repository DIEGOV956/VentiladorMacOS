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
    @ObservedObject var engine: AdaptiveLearningEngine
    @State private var showResetAllAlert = false
    @ObservedObject private var langManager = LanguageManager.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                headerCard
                persistenceHealthCard
                if engine.learningActivity.isObserving {
                    activeObservationCard
                }
                neuralBrainCard
                modelTransparencyCard
                if let pred = engine.activePrediction, pred.shouldActNow {
                    activePredictionCard(pred)
                }
                pidPerformanceCard
                if engine.sortedProfiles.isEmpty {
                    emptyStateCard
                } else {
                    learnedProfilesList
                }
            }
            .padding(16)
        }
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
                    .font(.caption.bold())
                Spacer()
                Label(
                    engine.persistenceIssue == nil ? "Protegida".localized : "Revisar".localized,
                    systemImage: engine.persistenceIssue == nil ? "checkmark.shield.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(engine.persistenceIssue == nil ? .green : .orange)
            }

            HStack(spacing: 14) {
                if let savedAt = engine.lastSavedAt {
                    Label("Guardado %@".localized(savedAt.formatted(date: .abbreviated, time: .shortened)), systemImage: "clock")
                } else {
                    Label("Se guardará con la primera muestra".localized, systemImage: "hourglass")
                }
                Label(
                    engine.hasLearningBackup ? "Copia de seguridad disponible".localized : "Preparando copia de seguridad".localized,
                    systemImage: engine.hasLearningBackup ? "doc.on.doc.fill" : "doc.badge.clock"
                )
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let issue = engine.persistenceIssue {
                Text(issue.localized)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else {
                Text("Los perfiles, la regresión y el ajuste PID se validan antes de cargar y conservan automáticamente una generación anterior.".localized)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(.green.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.green.opacity(0.18), lineWidth: 0.8)
        }
    }

    private var activeObservationCard: some View {
        let activity = engine.learningActivity
        let names = activity.appNames.joined(separator: " + ")
        let elapsedMinutes = Int(activity.longestObservationDuration / 60)
        let remainingMinutes = max(Int(ceil(activity.secondsUntilNextCheckpoint / 60)), 1)

        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Aprendiendo ahora".localized, systemImage: "waveform.path.ecg")
                    .font(.caption.bold())
                    .foregroundStyle(.cyan)
                Spacer()
                Text("%d %%".localized(Int(activity.progressToNextCheckpoint * 100)))
                    .font(.caption.monospacedDigit().bold())
                    .foregroundStyle(.cyan)
            }

            Text(names)
                .font(.system(size: 13, weight: .semibold))

            ProgressView(value: activity.progressToNextCheckpoint)
                .tint(.cyan)

            Text("%d min observados · guardará una muestra continua en %d min".localized(
                elapsedMinutes,
                remainingMinutes
            ))
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Si la carga termina antes, la observación se guarda desde los 15 segundos. Durante usos largos el modelo consolida una muestra cada cinco minutos y continúa aprendiendo.".localized)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .glassEffect(.regular.tint(.cyan.opacity(0.10)), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Tarjeta de Encabezado

    private var headerCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "brain.head.profile")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.blue.gradient)

            VStack(alignment: .leading, spacing: 3) {
                Text("Motor inteligente local".localized)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                let appCount  = engine.profiledAppCount
                let sessCount = engine.totalSessionsLearned
                if langManager.currentLanguage == .en {
                    Text("\(appCount) profiled app\(appCount == 1 ? "" : "s") · \(sessCount) real observation\(sessCount == 1 ? "" : "s")")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(appCount) app\(appCount == 1 ? "" : "s") perfiladas · \(sessCount) observaciones reales")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Toggle("", isOn: $engine.isEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .help("Activar/desactivar el aprendizaje adaptativo".localized)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var neuralBrainCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Red Neuronal Térmica On-Device (IA)".localized, systemImage: "brain.filled.head.profile")
                    .font(.caption.bold())
                    .foregroundStyle(.cyan)
                Spacer()
                Text("%d %% Confianza IA".localized(engine.neuralConfidencePercent))
                    .font(.caption.monospacedDigit().bold())
                    .foregroundStyle(.cyan)
            }

            if let workload = engine.neuralBrain.currentWorkload {
                HStack(spacing: 8) {
                    Image(systemName: workload.category.icon)
                        .foregroundStyle(workload.category.badgeColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(workload.category.rawValue)
                            .font(.system(size: 12, weight: .bold))
                        Text(workload.reason)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("Auto-Detectado".localized)
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(workload.category.badgeColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(workload.category.badgeColor)
                }
                .padding(10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Label("%d pasadas neuronales".localized(engine.neuralBrain.neuralNetwork.trainingSampleCount), systemImage: "network")
                Spacer()
                Label("Precisión: %@".localized(engine.neuralBrain.rmseDisplay), systemImage: "target")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Text("Perceptrón multicapa (MLP) con activación GELU entrenado localmente. Modela patrones térmicos y acoplamiento CPU/GPU en tiempo real sin nube ni telemetría.".localized)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .glassEffect(.regular.tint(.cyan.opacity(0.08)), in: RoundedRectangle(cornerRadius: 12))
    }

    private var modelTransparencyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Regresión online explicable".localized, systemImage: "function")
                    .font(.caption.bold())
                Spacer()
                if langManager.currentLanguage == .en {
                    Text("\(Int(engine.modelConfidence * 100))% maturity")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.purple)
                } else {
                    Text("\(Int(engine.modelConfidence * 100)) % de madurez")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.purple)
                }
            }

            ProgressView(value: engine.modelConfidence)
                .tint(.purple)

            HStack {
                if langManager.currentLanguage == .en {
                    Label("\(engine.modelSampleCount) samples trained", systemImage: "chart.dots.scatter")
                } else {
                    Label("\(engine.modelSampleCount) muestras entrenadas", systemImage: "chart.dots.scatter")
                }
                Spacer()
                if let error = engine.modelRMSECelsius {
                    Label("Error RMSE %@ °C".localized(String(format: "%.1f", error)), systemImage: "scope")
                } else {
                    Label("Esperando sesiones".localized, systemImage: "hourglass")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let mae = engine.modelMAECelsius, let bias = engine.modelBiasCelsius {
                HStack {
                    Label("MAE %@ °C".localized(String(format: "%.1f", mae)), systemImage: "ruler")
                    Spacer()
                    Label("Sesgo %@ °C".localized(String(format: "%+.1f", bias)), systemImage: "arrow.left.and.right")
                    Spacer()
                    Label("Validada %@".localized(engine.modelValidatedConfidence.formatted(.percent.precision(.fractionLength(0)))), systemImage: "checkmark.seal")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Text("Validación prequential: primero predice cada sesión y solo después aprende de su resultado. Combina temperatura inicial, carga CPU, duración y hora; no usa perfiles descargados, nube ni IA generativa.".localized)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .glassEffect(.regular.tint(.purple.opacity(0.08)), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Tarjeta de Predicción Activa

    private func activePredictionCard(_ pred: ThermalPrediction) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "wand.and.stars.inverse")
                .font(.system(size: 26))
                .foregroundStyle(.yellow)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Predicción activa".localized)
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(pred.confidenceLabel.localized)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.yellow.opacity(0.25), in: Capsule())
                        .foregroundStyle(.yellow.mix(with: .primary, by: 0.3))
                }
                Text("\(pred.appName) → Pre-ramp a \(Int(pred.recommendedPreRampRPM)) RPM")
                    .font(.system(size: 13, weight: .semibold))
                HStack(spacing: 8) {
                    Label("\(Int(pred.expectedPeakTemp))°C \("esperado".localized)",
                          systemImage: "thermometer.high")
                    Text("·")
                    Label("en ~%ds".localized(Int(pred.expectedTimeToHeat)),
                          systemImage: "clock")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if pred.isComboEffect, let partner = pred.comboPartnerName {
                    Label("Efecto combinado con %@".localized(partner),
                          systemImage: "link")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text(pred.explanation.localized)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .background(.yellow.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.yellow.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Tarjeta Rendimiento PID

    private var pidPerformanceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Rendimiento del Controlador PID".localized)
                .font(.caption.bold())
                .foregroundStyle(.secondary)

            HStack(alignment: .top, spacing: 14) {
                // Indicador circular de score
                VStack(spacing: 4) {
                    let score = engine.pidTracker.performanceScore
                    let color = engine.pidTracker.statusColor
                    let hasSufficientData = engine.pidTracker.hasSufficientData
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
                        Text(hasSufficientData ? "\(Int(score * 100))%" : "—")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(color)
                    }
                    Text(engine.pidTracker.statusDescription.localized)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(width: 70)
                }

                // Eventos registrados
                VStack(alignment: .leading, spacing: 5) {
                    pidEventRow(icon: "arrow.up.circle.fill", color: .orange,
                                count: engine.pidTracker.undershotCycles,
                                label: "Refrigeración insuficiente (temp > 85°C)".localized)
                    pidEventRow(icon: "arrow.down.circle.fill", color: .blue,
                                count: engine.pidTracker.overshotCycles,
                                label: "Ciclos sobreenfriando innecesariamente".localized)
                    pidEventRow(icon: "flame.fill", color: .red,
                                count: engine.pidTracker.criticalCycles,
                                label: "Eventos térmicos críticos (>92°C)".localized)
                    Text("\(engine.pidTracker.totalCycles) \("ciclos analizados en total".localized)")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                }

                Spacer()

                // Ganancias aprendidas
                VStack(alignment: .trailing, spacing: 3) {
                    Text("Ganancias aprendidas".localized)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    pidGainBadge(label: "ΔKp", value: engine.pidTracker.kpBias)
                    pidGainBadge(label: "ΔKd", value: engine.pidTracker.kdBias)
                }
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Lista de Perfiles Aprendidos

    private var learnedProfilesList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Perfiles Térmicos Aprendidos".localized)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 12) {
                    Button {
                        engine.importFromFile()
                    } label: {
                        Label("Importar".localized, systemImage: "arrow.down.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)

                    Button {
                        engine.exportToFile()
                    } label: {
                        Label("Exportar".localized, systemImage: "arrow.up.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)

                    Button {
                        showResetAllAlert = true
                    } label: {
                        Label("Resetear todo".localized, systemImage: "trash")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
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
                .font(.system(size: 48))
                .foregroundStyle(.blue.opacity(0.35))
            Text("Sin datos aprendidos aún".localized)
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("Activa el modo Inteligente y usa apps demandantes como Xcode, Blender, Final Cut o LM Studio. El modelo guarda una observación cuando termina la carga y, durante usos largos, cada cinco minutos. Tras tres observaciones podrá actuar con una confianza inicial verificable.".localized)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Helpers de subvistas

    private func pidEventRow(icon: String, color: Color,
                             count: Int, label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(count > 0 ? color : .gray)
                .font(.caption)
            Text("\(count)")
                .font(.caption.bold())
                .foregroundStyle(count > 0 ? color : .secondary)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
    }

    private func pidGainBadge(label: String, value: Double) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
            Text(String(format: "%+.4f", value))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(value > 0.001 ? .orange :
                                 value < -0.001 ? .blue : .secondary)
        }
    }
}

// MARK: - Fila Expandible de Perfil de App

struct AppProfileRow: View {
    let profile: AppThermalProfile
    let onReset: () -> Void
    @State private var isExpanded = false
    @ObservedObject private var langManager = LanguageManager.shared

    var body: some View {
        VStack(spacing: 0) {

            // ── Cabecera colapsada ─────────────────────────────────────
            Button {
                withAnimation(.spring(duration: 0.3, bounce: 0.08)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    // Insignia con inicial del app
                    ZStack {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(profile.heatCategoryColor.opacity(0.15))
                            .frame(width: 36, height: 36)
                        Text(String(profile.displayName.prefix(2)).uppercased())
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(profile.heatCategoryColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(profile.displayName)
                                .font(.system(size: 13, weight: .semibold))
                            ConfidenceBadge(confidence: profile.confidence)
                        }
                        Text("Pico: %@  ·  Pre-ramp: %d RPM  ·  aprendido %d×".localized(
                            String(format: "%.0f°C", profile.avgPeakTemp),
                            Int(profile.recommendedPreRampRPM),
                            profile.observationCount
                        ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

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
                                   value: "\(Int(profile.avgRPMNeeded)) RPM",
                                   label: "RPM típico".localized,
                                   color: .blue)
                        MetricTile(icon: "cpu",
                                   value: "\(String(format: "%.0f%%", profile.avgCPUUsage * 100))",
                                   label: "Carga CPU".localized,
                                   color: .green)
                        MetricTile(icon: "timer",
                                   value: "\(Int(profile.avgTimeToHeat))s",
                                   label: "Hasta calor".localized,
                                   color: .purple)
                        MetricTile(icon: "chart.line.uptrend.xyaxis",
                                   value: "\(String(format: "%.1f°/min", profile.avgHeatingRate))",
                                   label: "Tasa calent.".localized,
                                   color: .orange)
                    }

                    // Info de pre-ramp
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.fill")
                            .font(.caption).foregroundStyle(.yellow)
                        Text("Pre-ramp al abrir:".localized)
                            .font(.caption).foregroundStyle(.secondary)
                        Text("\(Int(profile.recommendedPreRampRPM)) RPM")
                            .font(.caption.bold())
                        Text("(conf. \(Int(profile.confidence * 100))%)")
                            .font(.caption).foregroundStyle(.tertiary)
                    }

                    // Efectos combinados
                    if !profile.comboMultipliers.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Efectos combinados detectados:".localized)
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            ForEach(
                                Array(profile.comboMultipliers).sorted { $0.value > $1.value },
                                id: \.key
                            ) { (id, mult) in
                                HStack(spacing: 5) {
                                    Image(systemName: "link.circle.fill")
                                        .font(.caption).foregroundStyle(.orange)
                                    Text("Con %@:".localized(id.components(separatedBy: ".").last ?? id))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text("\(String(format: "+%.0f%%", (mult - 1) * 100)) \("más caliente".localized)")
                                        .font(.caption.bold()).foregroundStyle(.orange)
                                }
                            }
                        }
                    }

                    // Patrón horario (mini gráfico de barras)
                    let hourData = profile.heatingByHourOfDay
                    if !hourData.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Patrón horario de calentamiento:".localized)
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            HStack(alignment: .bottom, spacing: 2) {
                                ForEach(0..<24, id: \.self) { h in
                                    if let rate = hourData[h] {
                                        let maxR = hourData.values.max() ?? 1
                                        let norm = maxR > 0 ? rate / maxR : 0
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .fill(
                                                profile.heatCategoryColor
                                                    .opacity(0.35 + norm * 0.65)
                                            )
                                            .frame(width: 5, height: max(3, norm * 22))
                                            .help("Hora \(h):00 — \(String(format: "%.1f°C/min", rate))")
                                    } else {
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .fill(Color.secondary.opacity(0.12))
                                            .frame(width: 5, height: 3)
                                    }
                                }
                            }
                            .frame(height: 26)
                            HStack {
                                Text("0h")
                                Spacer()
                                Text("12h")
                                Spacer()
                                Text("23h")
                            }
                            .font(.system(size: 8))
                            .foregroundStyle(.quaternary)
                        }
                    }

                    // Pie: última vez visto + botón reset
                    HStack {
                        Image(systemName: "clock")
                            .font(.caption2).foregroundStyle(.tertiary)
                        Text("Visto: %@".localized(profile.lastSeen.formatted(date: .abbreviated, time: .shortened)))
                            .font(.system(size: 10)).foregroundStyle(.tertiary)
                        Spacer()
                        Button {
                            withAnimation { onReset() }
                        } label: {
                            Label("Borrar perfil".localized, systemImage: "trash")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(profile.heatCategoryColor.opacity(0.2), lineWidth: 1)
        )
    }
}

// MARK: - Subcomponentes reutilizables

struct ConfidenceBadge: View {
    let confidence: Double
    @ObservedObject private var langManager = LanguageManager.shared

    var label: String {
        switch confidence {
        case ..<0.30: return "Aprendiendo".localized
        case 0.30..<0.60: return "Moderado".localized
        case 0.60..<0.90: return "Alto".localized
        default:          return "Experto".localized
        }
    }
    var color: Color {
        switch confidence {
        case ..<0.30: return .gray
        case 0.30..<0.60: return .yellow
        case 0.60..<0.90: return .green
        default:          return .blue
        }
    }
    var body: some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(color)
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(color.opacity(0.12), in: Capsule())
    }
}

struct MetricTile: View {
    let icon: String
    let value: String
    let label: String
    let color: Color
    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(color)
            Text(value)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text(label).font(.system(size: 9)).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(.background.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
    }
}
