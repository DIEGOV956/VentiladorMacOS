// NeuralThermalEngine.swift
// VentiladorMacOS — Motor de Inteligencia Artificial On-Device (Red Neuronal & Clasificador Autónomo).
//
// Procesa telemetría en tiempo real mediante una Red Neuronal Artificial (MLP)
// con capas ocultas y funciones de activación no lineales (GELU), aprendizaje continuo
// por descenso de gradiente (SGD con Momentum + Gradient Clipping + Weight Decay)
// y clasificación autónoma de cargas de trabajo con histéresis temporal.
//
// 100% Local · Sin dependencias de nube · Optimizado para Apple Silicon arm64.

import Foundation
import SwiftUI
import Combine
import VentiladorSMCCore

// MARK: - Clasificación Autónoma de Cargas de Trabajo

public enum WorkloadCategory: String, Codable, Sendable, CaseIterable {
    case gaming3D      = "Gaming & Emulación 3D"
    case heavyCompute  = "Compilación & Renderizado"
    case localAI       = "IA / NPU / Inferencia Local"
    case productivity  = "Productividad Ligera"
    case idle          = "Reposo / Fondo"

    public var icon: String {
        switch self {
        case .gaming3D:     return "gamecontroller.fill"
        case .heavyCompute: return "cpu.fill"
        case .localAI:      return "brain.head.profile"
        case .productivity: return "safari.fill"
        case .idle:         return "moon.stars.fill"
        }
    }

    public var badgeColor: Color {
        switch self {
        case .gaming3D:     return .purple
        case .heavyCompute: return .orange
        case .localAI:      return .cyan
        case .productivity: return .blue
        case .idle:         return .green
        }
    }

    public var targetPreRampFraction: Double {
        switch self {
        case .gaming3D:     return 0.70  // 70% del régimen físico
        case .heavyCompute: return 0.60  // 60% del régimen físico
        case .localAI:      return 0.55  // 55% del régimen físico
        case .productivity: return 0.20  // 20% del régimen físico
        case .idle:         return 0.00  // Mínimo
        }
    }

    public var priority: Int {
        switch self {
        case .gaming3D:     return 4
        case .heavyCompute: return 3
        case .localAI:      return 2
        case .productivity: return 1
        case .idle:         return 0
        }
    }
}

public struct AutonomousWorkloadClassification: Sendable, Equatable {
    public let category: WorkloadCategory
    public let confidence: Double
    public let primaryProcessName: String
    public let reason: String
    public let isHeuristicallyBoosted: Bool

    public init(
        category: WorkloadCategory,
        confidence: Double,
        primaryProcessName: String,
        reason: String,
        isHeuristicallyBoosted: Bool
    ) {
        self.category = category
        self.confidence = min(max(confidence, 0.0), 1.0)
        self.primaryProcessName = primaryProcessName
        self.reason = reason
        self.isHeuristicallyBoosted = isHeuristicallyBoosted
    }
}

// MARK: - Clasificador Autónomo de Procesos y Cargas

public enum AutonomousWorkloadClassifier {
    /// Clasifica automáticamente una carga analizando la huella multidimensional de recursos
    public static func classify(
        activeBundleIDs: [String],
        appNames: [String: String],
        totalGameOrHeavyCPU: Double,
        maxProcessRSSMB: Double,
        gpuTemperature: Double,
        cpuTemperature: Double,
        thermalSlope: Double
    ) -> AutonomousWorkloadClassification {
        let safeCPU = totalGameOrHeavyCPU.isFinite ? max(0, totalGameOrHeavyCPU) : 0
        let safeRSS = maxProcessRSSMB.isFinite ? max(0, maxProcessRSSMB) : 0
        let safeGPU = gpuTemperature.isFinite ? gpuTemperature : 40.0
        let safeCPUtemp = cpuTemperature.isFinite ? cpuTemperature : 45.0
        let safeSlope = thermalSlope.isFinite ? thermalSlope : 0.0

        let isKnown3D = activeBundleIDs.contains { id in
            let name = appNames[id] ?? id
            return AdaptiveLearningEngine.is3DTranslationLayer(bundleID: id, displayName: name)
        }

        // 1. Detección heurística de Gaming 3D / Emulación
        if isKnown3D || (safeCPU > 140.0 && safeGPU > 68.0 && safeRSS > 350.0) {
            let primary = activeBundleIDs.first.flatMap { appNames[$0] } ?? "Juego 3D / Capa Metal"
            let confidence = isKnown3D ? 0.96 : min(0.92, 0.70 + (safeGPU - 68.0) * 0.01 + (safeCPU / 1000.0))
            return AutonomousWorkloadClassification(
                category: .gaming3D,
                confidence: confidence,
                primaryProcessName: primary,
                reason: "Alta demanda simultánea CPU (\(Int(safeCPU))%) y calentamiento activo de GPU (\(Int(safeGPU))°C)",
                isHeuristicallyBoosted: isKnown3D
            )
        }

        // 2. Detección de Compilación masiva o Renderizado
        if safeCPU > 240.0 && (safeGPU < safeCPUtemp - 12.0) {
            let primary = activeBundleIDs.first.flatMap { appNames[$0] } ?? "Proceso Multinúcleo"
            return AutonomousWorkloadClassification(
                category: .heavyCompute,
                confidence: 0.90,
                primaryProcessName: primary,
                reason: "Saturación sostenida de múltiples núcleos CPU con GPU en reposo relativo",
                isHeuristicallyBoosted: false
            )
        }

        // 3. Detección de Cargas de IA Local / Modelos LLM
        let hasAIFlavor = activeBundleIDs.contains { id in
            let lower = id.lowercased()
            return lower.contains("ollama") || lower.contains("mlx") || lower.contains("whisper") || lower.contains("llama")
        }
        if hasAIFlavor || (safeRSS > 3000.0 && safeCPU > 75.0) {
            let primary = activeBundleIDs.first.flatMap { appNames[$0] } ?? "Modelo IA / MLX"
            return AutonomousWorkloadClassification(
                category: .localAI,
                confidence: hasAIFlavor ? 0.94 : 0.82,
                primaryProcessName: primary,
                reason: "Alta huella en Memoria Unificada (\(Int(safeRSS)) MB) con inferencia activa",
                isHeuristicallyBoosted: hasAIFlavor
            )
        }

        // 4. Productividad normal vs Reposo
        if safeCPU > 20.0 || safeCPUtemp > 55.0 || safeSlope > 0.05 {
            let primary = activeBundleIDs.first.flatMap { appNames[$0] } ?? "Aplicación en uso"
            return AutonomousWorkloadClassification(
                category: .productivity,
                confidence: 0.75,
                primaryProcessName: primary,
                reason: "Carga de trabajo ligera / multitarea de escritorio",
                isHeuristicallyBoosted: false
            )
        }

        return AutonomousWorkloadClassification(
            category: .idle,
            confidence: 0.90,
            primaryProcessName: "Sistema",
            reason: "El procesador se encuentra en reposo con margen térmico amplio",
            isHeuristicallyBoosted: false
        )
    }
}

// MARK: - Filtro de Histéresis para Clasificación de Cargas

/// Evita oscilaciones rápidas ("fan hunting") manteniendo temporalmente clasificaciones de alta demanda
public struct WorkloadHysteresisFilter: Sendable {
    private(set) var activeClassification: AutonomousWorkloadClassification?
    private(set) var holdCyclesRemaining: Int = 0
    public let maxHoldCycles: Int

    public init(maxHoldCycles: Int = 8) { // ~16 a 24 segundos de estabilidad
        self.maxHoldCycles = maxHoldCycles
    }

    public mutating func update(raw: AutonomousWorkloadClassification) -> AutonomousWorkloadClassification {
        guard let current = activeClassification else {
            activeClassification = raw
            holdCyclesRemaining = (raw.category.priority >= 2) ? maxHoldCycles : 0
            return raw
        }

        // Si la nueva clasificación es de igual o mayor prioridad, actualizar inmediatamente
        if raw.category.priority >= current.category.priority {
            activeClassification = raw
            holdCyclesRemaining = (raw.category.priority >= 2) ? maxHoldCycles : 0
            return raw
        }

        // Si la nueva es de menor prioridad, aplicar retención temporal
        if holdCyclesRemaining > 0 {
            holdCyclesRemaining -= 1
            // Mantener la categoría alta pero decaer suavemente la confianza
            let decayedConfidence = max(0.60, current.confidence * 0.96)
            return AutonomousWorkloadClassification(
                category: current.category,
                confidence: decayedConfidence,
                primaryProcessName: current.primaryProcessName,
                reason: "\(current.reason) (Retención por histéresis)",
                isHeuristicallyBoosted: current.isHeuristicallyBoosted
            )
        } else {
            // Se agotó la ventana de retención: transición limpia a la categoría menor
            activeClassification = raw
            return raw
        }
    }

    public mutating func reset() {
        activeClassification = nil
        holdCyclesRemaining = 0
    }
}

// MARK: - Capa Densa Neuronal con Estabilidad Numérica y Regularización

public struct NeuralDenseLayer: Codable, Sendable {
    public var weights: [[Double]] // [numOutputs][numInputs]
    public var biases: [Double]   // [numOutputs]
    public var weightMomentum: [[Double]]
    public var biasMomentum: [Double]

    public init(numInputs: Int, numOutputs: Int) {
        let safeInputs = max(1, numInputs)
        let safeOutputs = max(1, numOutputs)
        let limit = sqrt(6.0 / Double(safeInputs + safeOutputs))

        var w: [[Double]] = []
        var wm: [[Double]] = []
        for _ in 0..<safeOutputs {
            var row: [Double] = []
            for _ in 0..<safeInputs {
                row.append(Double.random(in: -limit...limit))
            }
            w.append(row)
            wm.append([Double](repeating: 0.0, count: safeInputs))
        }
        self.weights = w
        self.biases = [Double](repeating: 0.01, count: safeOutputs)
        self.weightMomentum = wm
        self.biasMomentum = [Double](repeating: 0.0, count: safeOutputs)
    }

    public var isFinite: Bool {
        for row in weights {
            for v in row where !v.isFinite { return false }
        }
        for b in biases where !b.isFinite { return false }
        for row in weightMomentum {
            for vm in row where !vm.isFinite { return false }
        }
        for bm in biasMomentum where !bm.isFinite { return false }
        return true
    }

    public mutating func sanitize(numInputs: Int, numOutputs: Int) {
        if !isFinite || weights.count != numOutputs {
            self = NeuralDenseLayer(numInputs: numInputs, numOutputs: numOutputs)
        }
    }

    /// Activación GELU numéricamente estable
    @inline(__always)
    public static func gelu(_ x: Double) -> Double {
        let clampedX = min(max(x, -15.0), 15.0)
        let arg = sqrt(2.0 / .pi) * (clampedX + 0.044715 * pow(clampedX, 3))
        let clampedArg = min(max(arg, -15.0), 15.0)
        return 0.5 * clampedX * (1.0 + tanh(clampedArg))
    }

    /// Derivada aproximada de GELU numéricamente estable
    @inline(__always)
    public static func geluDerivative(_ x: Double) -> Double {
        let clampedX = min(max(x, -15.0), 15.0)
        let arg = sqrt(2.0 / .pi) * (clampedX + 0.044715 * pow(clampedX, 3))
        let clampedArg = min(max(arg, -15.0), 15.0)
        let th = tanh(clampedArg)
        let sech2 = max(0.0, 1.0 - th * th)
        let dArg = sqrt(2.0 / .pi) * (1.0 + 3.0 * 0.044715 * clampedX * clampedX)
        return 0.5 * (1.0 + th) + 0.5 * clampedX * sech2 * dArg
    }

    /// Forward pass
    public func forward(inputs: [Double], applyActivation: Bool = true) -> (raw: [Double], activated: [Double]) {
        var raw: [Double] = []
        var activated: [Double] = []
        raw.reserveCapacity(weights.count)
        activated.reserveCapacity(weights.count)

        for o in 0..<weights.count {
            var sum = biases[o]
            let wRow = weights[o]
            let inCount = min(wRow.count, inputs.count)
            for i in 0..<inCount {
                sum += wRow[i] * inputs[i]
            }
            raw.append(sum)
            activated.append(applyActivation ? Self.gelu(sum) : sum)
        }
        return (raw, activated)
    }
}

// MARK: - Red Neuronal Artificial On-Device con SGD, Momentum y Gradient Clipping

public struct ThermalNeuralNetwork: Codable, Sendable {
    public var schemaVersion: Int = 1
    public var layer1: NeuralDenseLayer // 10 -> 16
    public var layer2: NeuralDenseLayer // 16 -> 8
    public var layer3: NeuralDenseLayer // 8 -> 1

    public var trainingSampleCount: Int = 0
    public var meanSquaredError: Double = 0.01
    public var learningRate: Double = 0.006
    public var momentum: Double = 0.85
    public var weightDecay: Double = 1e-5
    public var gradientClipThreshold: Double = 1.5

    public init() {
        self.schemaVersion = 1
        self.layer1 = NeuralDenseLayer(numInputs: 10, numOutputs: 16)
        self.layer2 = NeuralDenseLayer(numInputs: 16, numOutputs: 8)
        self.layer3 = NeuralDenseLayer(numInputs: 8, numOutputs: 1)
    }

    public var isHealthy: Bool {
        layer1.isFinite && layer2.isFinite && layer3.isFinite &&
        meanSquaredError.isFinite && meanSquaredError >= 0
    }

    public mutating func resetToHealthyDefaults() {
        self.layer1 = NeuralDenseLayer(numInputs: 10, numOutputs: 16)
        self.layer2 = NeuralDenseLayer(numInputs: 16, numOutputs: 8)
        self.layer3 = NeuralDenseLayer(numInputs: 8, numOutputs: 1)
        self.meanSquaredError = 0.01
        self.trainingSampleCount = max(0, min(trainingSampleCount, 5))
    }

    public var confidence: Double {
        min(1.0, Double(trainingSampleCount) / 25.0)
    }

    public var rootMeanSquaredErrorCelsius: Double {
        let safeMSE = (meanSquaredError.isFinite && meanSquaredError >= 0) ? meanSquaredError : 0.01
        return min(max(sqrt(safeMSE) * 100.0, 0.5), 25.0)
    }

    /// Extrae vector de 10 características normalizadas para la red neuronal
    public static func extractFeatures(
        startTemp: Double,
        cpuTemp: Double,
        gpuTemp: Double,
        cpuUsage: Double,
        durationSeconds: Double,
        hourOfDay: Int,
        isOnBattery: Bool,
        workloadFraction: Double
    ) -> [Double] {
        let safeStart = (startTemp.isFinite && startTemp > 0) ? startTemp : 45.0
        let safeCPU = (cpuTemp.isFinite && cpuTemp > 0) ? cpuTemp : 50.0
        let safeGPU = (gpuTemp.isFinite && gpuTemp > 0) ? gpuTemp : 45.0
        let safeUsage = (cpuUsage.isFinite && cpuUsage >= 0) ? cpuUsage : 0.1
        let safeDur = (durationSeconds.isFinite && durationSeconds >= 0) ? durationSeconds : 0.0
        let safeWorkload = (workloadFraction.isFinite && workloadFraction >= 0) ? workloadFraction : 0.5

        let normStart = min(max(safeStart / 100.0, 0.2), 1.2)
        let normCPU = min(max(safeCPU / 100.0, 0.2), 1.2)
        let normGPU = min(max(safeGPU / 100.0, 0.2), 1.2)
        let normUsage = min(max(safeUsage, 0.0), 1.0)
        let normDur = min(max(safeDur / 600.0, 0.0), 1.0) // Escala de 10 minutos
        let angle = Double(abs(hourOfDay) % 24) / 24.0 * 2.0 * .pi
        let normBatt = isOnBattery ? 1.0 : 0.0
        let normWorkload = min(max(safeWorkload, 0.0), 1.0)
        let interaction = normUsage * normGPU

        return [
            normStart,      // 0: Temp inicial
            normCPU,        // 1: Temp CPU
            normGPU,        // 2: Temp GPU
            normUsage,      // 3: Carga CPU
            normDur,        // 4: Duración (Heat Soak)
            sin(angle),     // 5: Hora sin
            cos(angle),     // 6: Hora cos
            normBatt,       // 7: Batería/AC
            normWorkload,   // 8: Fracción de demanda
            interaction     // 9: Interacción CPU*GPU
        ]
    }

    /// Inferencia predictiva con guardas de robustez y auto-recuperación
    public mutating func predict(features: [Double]) -> Double {
        guard features.count == 10, features.allSatisfy({ $0.isFinite }) else {
            return 55.0
        }

        if !isHealthy {
            resetToHealthyDefaults()
        }

        let (_, h1) = layer1.forward(inputs: features, applyActivation: true)
        let (_, h2) = layer2.forward(inputs: h1, applyActivation: true)
        let (_, out) = layer3.forward(inputs: h2, applyActivation: false)

        guard let rawOutput = out.first, rawOutput.isFinite else {
            resetToHealthyDefaults()
            return 60.0
        }

        // Desnormalizar a escala Celsius segura (30.0 - 115.0 °C)
        return min(max(rawOutput * 100.0, 30.0), 115.0)
    }

    /// Inferencia no mutante de sólo lectura
    public func predictReadOnly(features: [Double]) -> Double {
        guard features.count == 10, features.allSatisfy({ $0.isFinite }), isHealthy else {
            return 55.0
        }
        let (_, h1) = layer1.forward(inputs: features, applyActivation: true)
        let (_, h2) = layer2.forward(inputs: h1, applyActivation: true)
        let (_, out) = layer3.forward(inputs: h2, applyActivation: false)
        let rawOutput = out.first ?? 0.60
        return min(max(rawOutput * 100.0, 30.0), 115.0)
    }

    /// Entrenamiento en línea con SGD + Momentum + Gradient Clipping + Weight Decay
    public mutating func train(features: [Double], targetTempCelsius: Double) {
        guard features.count == 10,
              features.allSatisfy({ $0.isFinite }),
              targetTempCelsius.isFinite,
              targetTempCelsius >= 25.0 && targetTempCelsius <= 125.0 else {
            return
        }

        if !isHealthy {
            resetToHealthyDefaults()
        }

        let normalizedTarget = targetTempCelsius / 100.0

        // Tasa de aprendizaje adaptativa ligeramente decayente para máxima estabilidad
        let effectiveLR = max(0.001, learningRate / (1.0 + 0.003 * Double(trainingSampleCount)))

        // 1. Forward Pass
        let (raw1, h1) = layer1.forward(inputs: features, applyActivation: true)
        let (raw2, h2) = layer2.forward(inputs: h1, applyActivation: true)
        let (_, out) = layer3.forward(inputs: h2, applyActivation: false)

        guard let predicted = out.first, predicted.isFinite else {
            resetToHealthyDefaults()
            return
        }

        // 2. Error y Gradient Clipping en la salida
        let error = min(max(predicted - normalizedTarget, -gradientClipThreshold), gradientClipThreshold)
        let sampleLoss = error * error

        trainingSampleCount += 1
        let count = Double(trainingSampleCount)
        meanSquaredError = (meanSquaredError * (count - 1) + sampleLoss) / count

        // 3. Backprop: Capa 3
        let dOut = error
        for i in 0..<layer3.weights[0].count {
            let grad = min(max(dOut * h2[i], -gradientClipThreshold), gradientClipThreshold)
            layer3.weightMomentum[0][i] = momentum * layer3.weightMomentum[0][i] - effectiveLR * grad
            layer3.weights[0][i] = layer3.weights[0][i] * (1.0 - effectiveLR * weightDecay) + layer3.weightMomentum[0][i]
        }
        layer3.biasMomentum[0] = momentum * layer3.biasMomentum[0] - effectiveLR * dOut
        layer3.biases[0] += layer3.biasMomentum[0]

        // 4. Backprop: Capa 2
        var dH2 = [Double](repeating: 0.0, count: h2.count)
        for i in 0..<h2.count {
            dH2[i] = dOut * layer3.weights[0][i]
        }
        for o in 0..<layer2.weights.count {
            let dAct = NeuralDenseLayer.geluDerivative(raw2[o])
            let delta = min(max(dH2[o] * dAct, -gradientClipThreshold), gradientClipThreshold)
            for i in 0..<layer2.weights[o].count {
                let grad = min(max(delta * h1[i], -gradientClipThreshold), gradientClipThreshold)
                layer2.weightMomentum[o][i] = momentum * layer2.weightMomentum[o][i] - effectiveLR * grad
                layer2.weights[o][i] = layer2.weights[o][i] * (1.0 - effectiveLR * weightDecay) + layer2.weightMomentum[o][i]
            }
            layer2.biasMomentum[o] = momentum * layer2.biasMomentum[o] - effectiveLR * delta
            layer2.biases[o] += layer2.biasMomentum[o]
        }

        // 5. Backprop: Capa 1
        var dH1 = [Double](repeating: 0.0, count: h1.count)
        for i in 0..<h1.count {
            var sum = 0.0
            for o in 0..<layer2.weights.count {
                sum += dH2[o] * layer2.weights[o][i]
            }
            dH1[i] = sum
        }
        for o in 0..<layer1.weights.count {
            let dAct = NeuralDenseLayer.geluDerivative(raw1[o])
            let delta = min(max(dH1[o] * dAct, -gradientClipThreshold), gradientClipThreshold)
            for i in 0..<layer1.weights[o].count {
                let grad = min(max(delta * features[i], -gradientClipThreshold), gradientClipThreshold)
                layer1.weightMomentum[o][i] = momentum * layer1.weightMomentum[o][i] - effectiveLR * grad
                layer1.weights[o][i] = layer1.weights[o][i] * (1.0 - effectiveLR * weightDecay) + layer1.weightMomentum[o][i]
            }
            layer1.biasMomentum[o] = momentum * layer1.biasMomentum[o] - effectiveLR * delta
            layer1.biases[o] += layer1.biasMomentum[o]
        }
    }
}

// MARK: - Cerebro Térmico Autónomo IA de Alto Rendimiento

@MainActor
public final class ThermalNeuralBrain: ObservableObject {
    @Published public private(set) var neuralNetwork = ThermalNeuralNetwork()
    @Published public private(set) var currentWorkload: AutonomousWorkloadClassification? = nil
    @Published public private(set) var isAIPilotActive: Bool = true
    @Published public private(set) var latestPredictedPeakCelsius: Double = 50.0

    private var hysteresisFilter = WorkloadHysteresisFilter(maxHoldCycles: 8)
    private var smoothedTargetRPM: Double? = nil
    private var pendingSavesCount: Int = 0
    private var lastSaveTime: Date = .distantPast
    private let persistenceEnabled: Bool

    private var appSupportDir: URL {
        let paths = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        let dir = paths[0].appendingPathComponent("VentiladorMacOS", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var saveURL: URL {
        appSupportDir.appendingPathComponent("neural_weights.json")
    }

    public init(persistenceEnabled: Bool = true) {
        self.persistenceEnabled = persistenceEnabled
        if persistenceEnabled {
            loadNeuralWeights()
        }
    }

    public var neuralConfidencePercent: Int {
        Int(neuralNetwork.confidence * 100)
    }

    public var rmseDisplay: String {
        String(format: "±%.1f°C", neuralNetwork.rootMeanSquaredErrorCelsius)
    }

    public func resetLearning() {
        neuralNetwork = ThermalNeuralNetwork()
        currentWorkload = nil
        latestPredictedPeakCelsius = 50.0
        smoothedTargetRPM = nil
        hysteresisFilter = WorkloadHysteresisFilter(maxHoldCycles: 8)
        pendingSavesCount = 0
        lastSaveTime = Date()
        saveNeuralWeights()
    }

    /// In-memory data for screenshots and visual tests. This intentionally
    /// does not read or write the user's neural model on disk.
    func configurePreviewState() {
        neuralNetwork = ThermalNeuralNetwork()
        neuralNetwork.trainingSampleCount = 25
        neuralNetwork.meanSquaredError = 0.0016
        currentWorkload = nil
        latestPredictedPeakCelsius = 79.1
        smoothedTargetRPM = 3_850
        hysteresisFilter = WorkloadHysteresisFilter(maxHoldCycles: 8)
        pendingSavesCount = 0
        lastSaveTime = .distantPast
    }

    /// Evalúa la telemetría en tiempo real y produce la recomendación autónoma con filtros de seguridad
    public func processTelemetry(
        activeBundleIDs: [String],
        appNames: [String: String],
        currentTemp: Double,
        cpuTemp: Double,
        gpuTemp: Double,
        cpuUsage: Double,
        sessionDuration: TimeInterval,
        isOnBattery: Bool,
        minRPM: Double,
        maxRPM: Double
    ) -> (targetRPM: Double, prediction: Double, explanation: String) {
        let safeMinRPM = minRPM.isFinite ? max(0, minRPM) : 1200.0
        let safeMaxRPM = maxRPM.isFinite ? max(safeMinRPM + 100, maxRPM) : 6800.0
        let safeTemp = currentTemp.isFinite ? currentTemp : 50.0

        // 1. Clasificación con filtro de histéresis
        let rawWorkload = AutonomousWorkloadClassifier.classify(
            activeBundleIDs: activeBundleIDs,
            appNames: appNames,
            totalGameOrHeavyCPU: (cpuUsage.isFinite ? cpuUsage : 0.1) * 100.0,
            maxProcessRSSMB: 500.0,
            gpuTemperature: gpuTemp.isFinite ? gpuTemp : 45.0,
            cpuTemperature: cpuTemp.isFinite ? cpuTemp : 50.0,
            thermalSlope: 0.05
        )
        let filteredWorkload = hysteresisFilter.update(raw: rawWorkload)
        self.currentWorkload = filteredWorkload

        // 2. Extracción de características e inferencia neuronal
        let hour = Calendar.current.component(.hour, from: Date())
        let features = ThermalNeuralNetwork.extractFeatures(
            startTemp: safeTemp,
            cpuTemp: cpuTemp,
            gpuTemp: gpuTemp,
            cpuUsage: cpuUsage,
            durationSeconds: sessionDuration,
            hourOfDay: hour,
            isOnBattery: isOnBattery,
            workloadFraction: filteredWorkload.category.targetPreRampFraction
        )
        let neuralPeak = neuralNetwork.predict(features: features)

        // Suavizado exponencial de la predicción térmica para evitar fluctuaciones
        let alpha = 0.30
        let smoothedPeak = alpha * neuralPeak + (1.0 - alpha) * self.latestPredictedPeakCelsius
        self.latestPredictedPeakCelsius = smoothedPeak

        // 3. Cálculo de RPM autónomas
        let range = max(0, safeMaxRPM - safeMinRPM)
        let workloadFloor = safeMinRPM + range * filteredWorkload.category.targetPreRampFraction

        // Factor predictivo neuronal
        let neuralDemandFactor = min(max((smoothedPeak - 55.0) / 40.0, 0.0), 1.0)
        let neuralRPM = safeMinRPM + range * neuralDemandFactor

        var rawTarget = min(max(workloadFloor, neuralRPM), safeMaxRPM)

        // Factor de Batería (ahorro acústico a menos que sea crítico)
        if isOnBattery && safeTemp < 80.0 {
            rawTarget = safeMinRPM + (rawTarget - safeMinRPM) * 0.88
        }

        // SALVAGUARDA FÍSICA: Si la temperatura supera 93°C, máxima potencia inmediata
        if safeTemp >= 93.0 || (cpuTemp.isFinite && cpuTemp >= 95.0) {
            rawTarget = safeMaxRPM
        }

        let clampedTarget = min(max(rawTarget, safeMinRPM), safeMaxRPM)

        // Suavizado acústico de RPM
        let rpmAlpha = 0.35
        let prevRPM = smoothedTargetRPM ?? clampedTarget
        let finalTarget = rpmAlpha * clampedTarget + (1.0 - rpmAlpha) * prevRPM
        self.smoothedTargetRPM = finalTarget

        let explanation = "🧠 IA Autónomo (\(filteredWorkload.category.rawValue)): \(filteredWorkload.primaryProcessName) · Pico estimado \(Int(smoothedPeak))°C · RPM Preventivas: \(Int(finalTarget))"

        return (finalTarget, smoothedPeak, explanation)
    }

    public func trainNetwork(
        startTemp: Double,
        cpuTemp: Double,
        gpuTemp: Double,
        cpuUsage: Double,
        durationSeconds: Double,
        observedPeak: Double,
        isOnBattery: Bool
    ) {
        guard startTemp.isFinite, observedPeak.isFinite, observedPeak > 30.0 else { return }

        let hour = Calendar.current.component(.hour, from: Date())
        let features = ThermalNeuralNetwork.extractFeatures(
            startTemp: startTemp,
            cpuTemp: cpuTemp,
            gpuTemp: gpuTemp,
            cpuUsage: cpuUsage,
            durationSeconds: durationSeconds,
            hourOfDay: hour,
            isOnBattery: isOnBattery,
            workloadFraction: currentWorkload?.category.targetPreRampFraction ?? 0.5
        )
        neuralNetwork.train(features: features, targetTempCelsius: observedPeak)

        pendingSavesCount += 1
        let now = Date()
        if pendingSavesCount >= 3 || now.timeIntervalSince(lastSaveTime) > 30.0 {
            saveNeuralWeights()
            pendingSavesCount = 0
            lastSaveTime = now
        }
    }

    public func flushPendingSaves() {
        saveNeuralWeights()
        pendingSavesCount = 0
        lastSaveTime = Date()
    }

    private func saveNeuralWeights() {
        guard persistenceEnabled else { return }
        do {
            let data = try JSONEncoder().encode(neuralNetwork)
            try data.write(to: saveURL, options: .atomic)
        } catch {
            AppLogger.learning.error("Error saving neural weights: \(error.localizedDescription)")
        }
    }

    private func loadNeuralWeights() {
        guard persistenceEnabled else { return }
        guard FileManager.default.fileExists(atPath: saveURL.path) else { return }
        do {
            let data = try Data(contentsOf: saveURL)
            let decoded = try JSONDecoder().decode(ThermalNeuralNetwork.self, from: data)
            if decoded.isHealthy {
                self.neuralNetwork = decoded
            } else {
                quarantineCorruptedWeights(data: data)
                self.neuralNetwork = ThermalNeuralNetwork()
            }
        } catch {
            AppLogger.learning.error("Corrupted neural weights detected, quarantining...")
            if let data = try? Data(contentsOf: saveURL) {
                quarantineCorruptedWeights(data: data)
            }
            self.neuralNetwork = ThermalNeuralNetwork()
        }
    }

    private func quarantineCorruptedWeights(data: Data) {
        let timestamp = Int(Date().timeIntervalSince1970)
        let quarantineURL = appSupportDir.appendingPathComponent("neural_weights_corrupted_\(timestamp).json")
        try? data.write(to: quarantineURL, options: .atomic)
        try? FileManager.default.removeItem(at: saveURL)
    }
}
