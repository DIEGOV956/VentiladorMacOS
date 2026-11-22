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
import CryptoKit
#if canImport(Accelerate)
import Accelerate
#endif
import VentiladorSMCCore
import VentiladorXPCProtocol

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

enum NeuralTelemetryPublicationPolicy {
    static func shouldPublishWorkload(
        previous: AutonomousWorkloadClassification?,
        next: AutonomousWorkloadClassification
    ) -> Bool {
        guard let previous else { return true }
        return previous.category != next.category ||
            previous.primaryProcessName != next.primaryProcessName ||
            previous.isHeuristicallyBoosted != next.isHeuristicallyBoosted ||
            abs(previous.confidence - next.confidence) >= 0.03
    }

    static func shouldPublishPeak(previous: Double, next: Double) -> Bool {
        guard previous.isFinite, next.isFinite else { return previous != next }
        return abs(previous - next) >= 0.20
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
        thermalSlope: Double,
        gpuWorkloadEvidence: Bool = false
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

        // macOS does not expose a stable public per-process GPU percentage.
        // Combine real GPU temperature with a process identity that is known to
        // submit Metal/render work instead of inventing a utilization number.
        if gpuWorkloadEvidence && safeGPU > 58.0 && safeCPU > 35.0 {
            let primary = activeBundleIDs.first.flatMap { appNames[$0] } ?? "Carga Metal / GPU"
            return AutonomousWorkloadClassification(
                category: .heavyCompute,
                confidence: min(0.90, 0.78 + max(0, safeGPU - 58) * 0.01),
                primaryProcessName: primary,
                reason: "Proceso gráfico activo con presión térmica real de GPU (\(Int(safeGPU))°C)",
                isHeuristicallyBoosted: true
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
                reason: "Alta huella en Memoria Unificada (\(Int(safeRSS)) MiB) compatible con una posible carga de IA",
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
            let held = AutonomousWorkloadClassification(
                category: current.category,
                confidence: decayedConfidence,
                primaryProcessName: current.primaryProcessName,
                reason: "\(current.reason) (Retención por histéresis)",
                isHeuristicallyBoosted: current.isHeuristicallyBoosted
            )
            activeClassification = held
            return held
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

    /// Codable can produce finite arrays with incompatible dimensions. Every
    /// parameter and momentum tensor must match before inference or training
    /// indexes them; checking only the number of output rows is insufficient.
    public func hasValidShape(numInputs: Int, numOutputs: Int) -> Bool {
        numInputs > 0 && numOutputs > 0 &&
        weights.count == numOutputs &&
        weights.allSatisfy { $0.count == numInputs } &&
        biases.count == numOutputs &&
        weightMomentum.count == numOutputs &&
        weightMomentum.allSatisfy { $0.count == numInputs } &&
        biasMomentum.count == numOutputs
    }

    public mutating func sanitize(numInputs: Int, numOutputs: Int) {
        if !isFinite || !hasValidShape(numInputs: numInputs, numOutputs: numOutputs) {
            self = NeuralDenseLayer(numInputs: numInputs, numOutputs: numOutputs)
        }
    }

    /// Activación GELU numéricamente estable
    @inline(__always)
    public static func gelu(_ x: Double) -> Double {
        let clampedX = min(max(x, -15.0), 15.0)
        let arg = sqrt(2.0 / .pi) * (clampedX + 0.044715 * clampedX * clampedX * clampedX)
        let clampedArg = min(max(arg, -15.0), 15.0)
        return 0.5 * clampedX * (1.0 + tanh(clampedArg))
    }

    /// Derivada aproximada de GELU numéricamente estable
    @inline(__always)
    public static func geluDerivative(_ x: Double) -> Double {
        guard (-15...15).contains(x) else { return 0 }
        let clampedX = min(max(x, -15.0), 15.0)
        let arg = sqrt(2.0 / .pi) * (clampedX + 0.044715 * clampedX * clampedX * clampedX)
        let clampedArg = min(max(arg, -15.0), 15.0)
        let th = tanh(clampedArg)
        let sech2 = max(0.0, 1.0 - th * th)
        let dArg = sqrt(2.0 / .pi) * (1.0 + 3.0 * 0.044715 * clampedX * clampedX)
        return 0.5 * (1.0 + th) + 0.5 * clampedX * sech2 * dArg
    }

    /// Forward pass acelerado por hardware vectorial (vDSP / Apple Silicon)
    public func forward(inputs: [Double], applyActivation: Bool = true) -> (raw: [Double], activated: [Double]) {
        guard hasValidShape(numInputs: inputs.count, numOutputs: weights.count),
              isFinite,
              inputs.allSatisfy(\.isFinite) else { return ([], []) }
        return forwardValidated(inputs: inputs, applyActivation: applyActivation)
    }

    // The enclosing network validates all three layers once before a pass.
    // Public layer entry points retain their independent corruption guards.
    fileprivate func forwardValidated(inputs: [Double], applyActivation: Bool) -> (raw: [Double], activated: [Double]) {
        let count = weights.count
        var raw = [Double](repeating: 0.0, count: count)
        var activated = [Double](repeating: 0.0, count: count)

        #if canImport(Accelerate)
        inputs.withUnsafeBufferPointer { inBuf in
            guard let inBase = inBuf.baseAddress else { return }
            let inCount = inBuf.count
            for o in 0..<count {
                var sum = biases[o]
                let wRow = weights[o]
                let n = min(wRow.count, inCount)
                if n > 0 {
                    var dot: Double = 0.0
                    wRow.withUnsafeBufferPointer { wBuf in
                        if let wBase = wBuf.baseAddress {
                            vDSP_dotprD(wBase, 1, inBase, 1, &dot, vDSP_Length(n))
                        }
                    }
                    sum += dot
                }
                raw[o] = sum
                activated[o] = applyActivation ? Self.gelu(sum) : sum
            }
        }
        #else
        for o in 0..<count {
            var sum = biases[o]
            let wRow = weights[o]
            let inCount = min(wRow.count, inputs.count)
            for i in 0..<inCount {
                sum += wRow[i] * inputs[i]
            }
            raw[o] = sum
            activated[o] = applyActivation ? Self.gelu(sum) : sum
        }
        #endif
        return (raw, activated)
    }

    /// Inferencia optimizada directa a activación con aceleración vectorial hardware (vDSP / Apple Silicon)
    public func forwardActivated(inputs: [Double], applyActivation: Bool = true) -> [Double] {
        guard hasValidShape(numInputs: inputs.count, numOutputs: weights.count),
              isFinite,
              inputs.allSatisfy(\.isFinite) else { return [] }
        return forwardActivatedValidated(inputs: inputs, applyActivation: applyActivation)
    }

    fileprivate func forwardActivatedValidated(inputs: [Double], applyActivation: Bool) -> [Double] {
        let count = weights.count
        var activated = [Double](repeating: 0.0, count: count)

        #if canImport(Accelerate)
        inputs.withUnsafeBufferPointer { inBuf in
            guard let inBase = inBuf.baseAddress else { return }
            let inCount = inBuf.count
            for o in 0..<count {
                var sum = biases[o]
                let wRow = weights[o]
                let n = min(wRow.count, inCount)
                if n > 0 {
                    var dot: Double = 0.0
                    wRow.withUnsafeBufferPointer { wBuf in
                        if let wBase = wBuf.baseAddress {
                            vDSP_dotprD(wBase, 1, inBase, 1, &dot, vDSP_Length(n))
                        }
                    }
                    sum += dot
                }
                activated[o] = applyActivation ? Self.gelu(sum) : sum
            }
        }
        #else
        for o in 0..<count {
            var sum = biases[o]
            let wRow = weights[o]
            let inCount = min(wRow.count, inputs.count)
            for i in 0..<inCount {
                sum += wRow[i] * inputs[i]
            }
            activated[o] = applyActivation ? Self.gelu(sum) : sum
        }
        #endif
        return activated
    }
}

// MARK: - Red Neuronal Artificial On-Device con SGD, Momentum y Gradient Clipping

public struct ThermalNeuralNetwork: Codable, Sendable {
    public static let currentSchemaVersion = 2
    public var schemaVersion: Int = 2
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
        self.schemaVersion = Self.currentSchemaVersion
        self.layer1 = NeuralDenseLayer(numInputs: 10, numOutputs: 16)
        self.layer2 = NeuralDenseLayer(numInputs: 16, numOutputs: 8)
        self.layer3 = NeuralDenseLayer(numInputs: 8, numOutputs: 1)
    }

    public var isHealthy: Bool {
        schemaVersion == Self.currentSchemaVersion &&
        trainingSampleCount >= 0 && trainingSampleCount < Int.max &&
        learningRate.isFinite && learningRate > 0 && learningRate <= 0.1 &&
        momentum.isFinite && (0..<1).contains(momentum) &&
        weightDecay.isFinite && (0...1).contains(weightDecay) &&
        gradientClipThreshold.isFinite && gradientClipThreshold > 0 && gradientClipThreshold <= 10 &&
        layer1.hasValidShape(numInputs: 10, numOutputs: 16) &&
        layer2.hasValidShape(numInputs: 16, numOutputs: 8) &&
        layer3.hasValidShape(numInputs: 8, numOutputs: 1) &&
        layer1.isFinite && layer2.isFinite && layer3.isFinite &&
        meanSquaredError.isFinite && meanSquaredError >= 0
    }

    public mutating func resetToHealthyDefaults() {
        let defaults = ThermalNeuralNetwork()
        self.schemaVersion = defaults.schemaVersion
        self.layer1 = defaults.layer1
        self.layer2 = defaults.layer2
        self.layer3 = defaults.layer3
        self.meanSquaredError = defaults.meanSquaredError
        self.trainingSampleCount = defaults.trainingSampleCount
        if !learningRate.isFinite || learningRate <= 0 || learningRate > 0.1 {
            learningRate = defaults.learningRate
        }
        if !momentum.isFinite || !(0..<1).contains(momentum) {
            momentum = defaults.momentum
        }
        if !weightDecay.isFinite || !(0...1).contains(weightDecay) {
            weightDecay = defaults.weightDecay
        }
        if !gradientClipThreshold.isFinite || gradientClipThreshold <= 0 || gradientClipThreshold > 10 {
            gradientClipThreshold = defaults.gradientClipThreshold
        }
    }

    public var confidence: Double {
        min(1.0, Double(trainingSampleCount) / 25.0)
    }

    /// Error-weighted model influence, separate from sample maturity. This is
    /// a conservative heuristic, not a calibrated probability of correctness.
    public var validatedConfidence: Double {
        guard isHealthy else { return 0 }
        return confidenceAfterValidation
    }

    /// Only use after validating the entire model in this operation. Keeping
    /// the arithmetic shared preserves the standalone confidence API's guards.
    private var confidenceAfterValidation: Double {
        guard trainingSampleCount > 0 else { return 0 }
        let rmse = sqrt(meanSquaredError) * 100.0
        guard rmse.isFinite else { return 0 }
        return confidence * max(0, 1.0 - rmse / 30.0)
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
        let angle = Double((hourOfDay % 24 + 24) % 24) / 24.0 * 2.0 * .pi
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
        predictWithConfidence(features: features).peak
    }

    /// A telemetry inference needs both values. Validate weights, momentum and
    /// shape once, then return a coherent pair from that same model revision.
    mutating func predictWithConfidence(features: [Double]) -> (peak: Double, confidence: Double) {
        guard features.count == 10, features.allSatisfy({ $0.isFinite }) else {
            return (55.0, 0)
        }

        if !isHealthy {
            resetToHealthyDefaults()
        }

        let h1 = layer1.forwardActivatedValidated(inputs: features, applyActivation: true)
        let h2 = layer2.forwardActivatedValidated(inputs: h1, applyActivation: true)
        let out = layer3.forwardActivatedValidated(inputs: h2, applyActivation: false)

        guard let rawOutput = out.first, rawOutput.isFinite else {
            resetToHealthyDefaults()
            return (60.0, 0)
        }

        // Desnormalizar a escala Celsius segura (30.0 - 115.0 °C)
        return (min(max(rawOutput * 100.0, 30.0), 115.0), confidenceAfterValidation)
    }

    /// Inferencia no mutante de sólo lectura
    public func predictReadOnly(features: [Double]) -> Double {
        guard features.count == 10, features.allSatisfy({ $0.isFinite }), isHealthy else {
            return 55.0
        }
        let h1 = layer1.forwardActivatedValidated(inputs: features, applyActivation: true)
        let h2 = layer2.forwardActivatedValidated(inputs: h1, applyActivation: true)
        let out = layer3.forwardActivatedValidated(inputs: h2, applyActivation: false)
        guard let rawOutput = out.first, rawOutput.isFinite else { return 55.0 }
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
        let (raw1, h1) = layer1.forwardValidated(inputs: features, applyActivation: true)
        let (raw2, h2) = layer2.forwardValidated(inputs: h1, applyActivation: true)
        let out = layer3.forwardActivatedValidated(inputs: h2, applyActivation: false)

        guard let predicted = out.first, predicted.isFinite else {
            resetToHealthyDefaults()
            return
        }

        // 2. Keep the actual squared prediction error for validation metrics.
        let rawError = predicted - normalizedTarget
        let sampleLoss = rawError * rawError
        guard sampleLoss.isFinite else {
            resetToHealthyDefaults()
            return
        }
        // Preserve cold-start convergence while the random initialization is
        // still collecting its first 25 observations. Once mature, Huber's
        // derivative limits isolated residuals above 15 °C and remains exactly
        // equivalent to the previous gradient near the target. Schema-2
        // weights, feature scaling and optimizer state remain compatible.
        // https://docs.pytorch.org/docs/2.9/generated/torch.nn.HuberLoss.html
        let residualLimit = trainingSampleCount < 25 ? gradientClipThreshold : min(0.15, gradientClipThreshold)
        let error = min(max(rawError, -residualLimit), residualLimit)

        trainingSampleCount += 1
        let count = Double(trainingSampleCount)
        meanSquaredError = (meanSquaredError * (count - 1) + sampleLoss) / count

        // Compute every delta from the same forward-pass weights before SGD
        // changes them. Layer 1 needs the GELU derivative of layer 2 as well.
        let dOut = error
        let deltas2 = h2.indices.map { i in
            min(max(dOut * layer3.weights[0][i] * NeuralDenseLayer.geluDerivative(raw2[i]),
                -gradientClipThreshold), gradientClipThreshold)
        }
        var deltas1 = [Double](repeating: 0, count: h1.count)
        // Visit each contiguous row once. Each neuron's additions retain the
        // same ordering as the column-wise reduction used by backpropagation.
        for output in deltas2.indices {
            let row = layer2.weights[output]
            let delta = deltas2[output]
            for input in row.indices {
                deltas1[input] += delta * row[input]
            }
        }
        for input in deltas1.indices {
            deltas1[input] = min(max(deltas1[input] * NeuralDenseLayer.geluDerivative(raw1[input]),
                -gradientClipThreshold), gradientClipThreshold)
        }

        // 3. SGD: Capa 3
        for i in 0..<layer3.weights[0].count {
            let grad = min(max(dOut * h2[i], -gradientClipThreshold), gradientClipThreshold)
            layer3.weightMomentum[0][i] = momentum * layer3.weightMomentum[0][i] - effectiveLR * grad
            layer3.weights[0][i] = layer3.weights[0][i] * (1.0 - effectiveLR * weightDecay) + layer3.weightMomentum[0][i]
        }
        layer3.biasMomentum[0] = momentum * layer3.biasMomentum[0] - effectiveLR * dOut
        layer3.biases[0] += layer3.biasMomentum[0]

        // 4. SGD: Capa 2
        for o in 0..<layer2.weights.count {
            let delta = deltas2[o]
            for i in 0..<layer2.weights[o].count {
                let grad = min(max(delta * h1[i], -gradientClipThreshold), gradientClipThreshold)
                layer2.weightMomentum[o][i] = momentum * layer2.weightMomentum[o][i] - effectiveLR * grad
                layer2.weights[o][i] = layer2.weights[o][i] * (1.0 - effectiveLR * weightDecay) + layer2.weightMomentum[o][i]
            }
            layer2.biasMomentum[o] = momentum * layer2.biasMomentum[o] - effectiveLR * delta
            layer2.biases[o] += layer2.biasMomentum[o]
        }

        // 5. SGD: Capa 1
        for o in 0..<layer1.weights.count {
            let delta = deltas1[o]
            for i in 0..<layer1.weights[o].count {
                let grad = min(max(delta * features[i], -gradientClipThreshold), gradientClipThreshold)
                layer1.weightMomentum[o][i] = momentum * layer1.weightMomentum[o][i] - effectiveLR * grad
                layer1.weights[o][i] = layer1.weights[o][i] * (1.0 - effectiveLR * weightDecay) + layer1.weightMomentum[o][i]
            }
            layer1.biasMomentum[o] = momentum * layer1.biasMomentum[o] - effectiveLR * delta
            layer1.biases[o] += layer1.biasMomentum[o]
        }
        if !isHealthy { resetToHealthyDefaults() }
    }
}

/// Validates size before decoding and bounds the actual read as well, so a
/// file that grows after the metadata check cannot allocate an unbounded Data.
enum NeuralModelPersistencePolicy {
    static let maximumBytes = 1024 * 1024

    enum ReadError: Error { case invalidSize }

    static func readData(from url: URL) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber,
              size.int64Value > 0,
              size.int64Value <= Int64(maximumBytes) else {
            throw ReadError.invalidSize
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        guard !data.isEmpty, data.count <= maximumBytes else {
            throw ReadError.invalidSize
        }
        return data
    }

    static func readValidatedSnapshot(from url: URL) throws -> (data: Data, model: ThermalNeuralNetwork) {
        let data = try readData(from: url)
        let model = try JSONDecoder().decode(ThermalNeuralNetwork.self, from: data)
        guard model.isHealthy else { throw CocoaError(.fileReadCorruptFile) }
        return (data, model)
    }
}

// MARK: - Cerebro Térmico Autónomo IA de Alto Rendimiento

@MainActor
public final class ThermalNeuralBrain: ObservableObject {
    @Published public private(set) var neuralNetwork = ThermalNeuralNetwork() {
        didSet {
            // Every mutation, including optimizer updates, repair and loading a
            // snapshot, invalidates the prediction/confidence pair together.
            invalidateInferenceCache()
        }
    }
    @Published public private(set) var currentWorkload: AutonomousWorkloadClassification? = nil
    @Published public private(set) var latestPredictedPeakCelsius: Double = 50.0

    private var hysteresisFilter = WorkloadHysteresisFilter(maxHoldCycles: 8)
    private var smoothedTargetRPM: Double? = nil
    private var smoothedPredictedPeak: Double = 50.0
    private var pendingSavesCount: Int = 0
    private var lastSaveTime: Date = .distantPast
    private var lastInferenceFeatures: [Double]?
    private var lastInferencePrediction: Double?
    private var lastInferenceValidatedConfidence: Double?
    private var replacesBackupAfterReset = false
    private let persistenceEnabled: Bool
    private let storageDirectoryOverride: URL?

    private var appSupportDir: URL {
        let defaultDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VentiladorMacOS", isDirectory: true)
        let dir = storageDirectoryOverride ?? defaultDirectory
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        // Keep learned local state private even when the directory pre-dates
        // this protection or the process umask is more permissive.
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: dir.path
        )
        return dir
    }

    private var saveURL: URL {
        appSupportDir.appendingPathComponent("neural_weights.json")
    }

    private var backupURL: URL {
        saveURL.appendingPathExtension("backup")
    }

    public init(persistenceEnabled: Bool = true, storageDirectory: URL? = nil) {
        self.persistenceEnabled = persistenceEnabled
        self.storageDirectoryOverride = storageDirectory
        if persistenceEnabled {
            loadNeuralWeights()
        }
    }

    public var neuralConfidencePercent: Int {
        Int(neuralNetwork.confidence * 100)
    }

    /// Read-only evidence for prospective evaluation. Cached features belong
    /// to the cached prediction; a nearby current vector must not replace them.
    func evaluationEvidence(initialTemperature: Double) -> ThermalEvaluationNeuralEvidence? {
        guard ThermalEvaluationPolicy.validTemperature(initialTemperature),
              neuralNetwork.isHealthy, let workload = currentWorkload,
              let features = lastInferenceFeatures, features.count == 10,
              let predicted = lastInferencePrediction,
              ThermalEvaluationPolicy.validTemperature(predicted),
              ThermalEvaluationPolicy.validTemperature(latestPredictedPeakCelsius) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(neuralNetwork) else { return nil }
        let identity = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return ThermalEvaluationNeuralEvidence(
            features: features, predictedPeak: max(initialTemperature, predicted),
            displayedPeak: max(initialTemperature, latestPredictedPeakCelsius),
            modelIdentity: identity, trainingSampleCount: neuralNetwork.trainingSampleCount,
            workloadCategory: workload.category.rawValue
        )
    }

    public var rmseDisplay: String {
        guard neuralNetwork.trainingSampleCount > 0, neuralNetwork.isHealthy else {
            return "Esperando sesiones".localized
        }
        return String(format: "%.1f °C", sqrt(neuralNetwork.meanSquaredError) * 100)
    }

    public func resetLearning() {
        neuralNetwork = ThermalNeuralNetwork()
        resetTelemetry()
        pendingSavesCount = 0
        lastSaveTime = Date()
        replacesBackupAfterReset = true
        saveNeuralWeights()
    }

    /// Clear transient inference after sleep, missing telemetry or disabling
    /// learning, while preserving the model learned from valid observations.
    public func resetTelemetry() {
        currentWorkload = nil
        latestPredictedPeakCelsius = 50.0
        smoothedPredictedPeak = 50.0
        smoothedTargetRPM = nil
        hysteresisFilter = WorkloadHysteresisFilter(maxHoldCycles: 8)
        invalidateInferenceCache()
    }

    private func invalidateInferenceCache() {
        lastInferenceFeatures = nil
        lastInferencePrediction = nil
        lastInferenceValidatedConfidence = nil
    }

    /// In-memory data for screenshots and visual tests. This intentionally
    /// does not read or write the user's neural model on disk.
    func configurePreviewState() {
        neuralNetwork = ThermalNeuralNetwork()
        neuralNetwork.trainingSampleCount = 25
        neuralNetwork.meanSquaredError = 0.0016
        currentWorkload = nil
        latestPredictedPeakCelsius = 79.1
        smoothedPredictedPeak = 79.1
        smoothedTargetRPM = 3_850
        hysteresisFilter = WorkloadHysteresisFilter(maxHoldCycles: 8)
        pendingSavesCount = 0
        lastSaveTime = .distantPast
        invalidateInferenceCache()
    }

    /// Evalúa la telemetría en tiempo real y produce la recomendación autónoma con filtros de seguridad.
    /// `predictionHorizon` is the future interval whose peak is being estimated,
    /// matching the observed window duration used for training. It is not the
    /// elapsed age of a workload; heat-soak has its own independent policy.
    public func processTelemetry(
        activeBundleIDs: [String],
        appNames: [String: String],
        currentTemp: Double,
        cpuTemp: Double,
        gpuTemp: Double,
        cpuUsage: Double,
        predictionHorizon: TimeInterval,
        isOnBattery: Bool,
        minRPM: Double,
        maxRPM: Double,
        thermalSlopePerSecond: Double = 0,
        workloadCPUFraction: Double? = nil,
        maxProcessRSSMB: Double = 0,
        gpuWorkloadEvidence: Bool = false,
        systemThermalPressure: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
        now: Date = Date()
    ) -> (targetRPM: Double, prediction: Double, explanation: String) {
        guard FanRPMRangePolicy.isValid(minimumRPM: minRPM, maximumRPM: maxRPM),
              SMCKit.isValidFanSpeed(minRPM), SMCKit.isValidFanSpeed(maxRPM) else {
            resetTelemetry()
            return (0, 55, "Límites físicos de ventiladores no disponibles")
        }
        let safeMinRPM = minRPM
        let safeMaxRPM = maxRPM
        let safeTemp = ThermalSignalPolicy.validTemperatureRange.contains(currentTemp) ? currentTemp : 50.0

        // 1. Clasificación con filtro de histéresis
        let rawWorkload = AutonomousWorkloadClassifier.classify(
            activeBundleIDs: activeBundleIDs,
            appNames: appNames,
            totalGameOrHeavyCPU: (
                workloadCPUFraction?.isFinite == true
                    ? max(0, workloadCPUFraction ?? 0)
                    : (cpuUsage.isFinite ? max(0, cpuUsage) : 0.1)
            ) * 100.0,
            maxProcessRSSMB: maxProcessRSSMB,
            gpuTemperature: gpuTemp.isFinite ? gpuTemp : 45.0,
            cpuTemperature: cpuTemp.isFinite ? cpuTemp : 50.0,
            thermalSlope: thermalSlopePerSecond,
            gpuWorkloadEvidence: gpuWorkloadEvidence
        )
        let filteredWorkload = hysteresisFilter.update(raw: rawWorkload)
        if NeuralTelemetryPublicationPolicy.shouldPublishWorkload(
            previous: currentWorkload,
            next: filteredWorkload
        ) {
            self.currentWorkload = filteredWorkload
        }

        // 2. Extracción de características e inferencia neuronal
        let hour = Calendar.current.component(.hour, from: now)
        let features = ThermalNeuralNetwork.extractFeatures(
            startTemp: safeTemp,
            cpuTemp: cpuTemp,
            gpuTemp: gpuTemp,
            cpuUsage: cpuUsage,
            durationSeconds: predictionHorizon,
            hourOfDay: hour,
            isOnBattery: isOnBattery,
            workloadFraction: filteredWorkload.category.targetPreRampFraction
        )
        let neuralPeak: Double
        let validatedConfidence: Double
        if let lastF = lastInferenceFeatures,
           let lastP = lastInferencePrediction,
           let lastConfidence = lastInferenceValidatedConfidence,
           zip(features, lastF).allSatisfy({ abs($0 - $1) < 0.003 }) {
            neuralPeak = lastP
            validatedConfidence = lastConfidence
        } else {
            let inference = neuralNetwork.predictWithConfidence(features: features)
            neuralPeak = inference.peak
            validatedConfidence = inference.confidence
            lastInferenceFeatures = features
            lastInferencePrediction = neuralPeak
            lastInferenceValidatedConfidence = validatedConfidence
        }

        // Suavizado exponencial de la predicción térmica para evitar fluctuaciones
        let alpha = 0.30
        let smoothedPeak = alpha * neuralPeak + (1.0 - alpha) * smoothedPredictedPeak
        smoothedPredictedPeak = smoothedPeak
        let reportedPeak = max(safeTemp, smoothedPeak)
        if latestPredictedPeakCelsius < safeTemp || NeuralTelemetryPublicationPolicy.shouldPublishPeak(
            previous: latestPredictedPeakCelsius, next: reportedPeak
        ) {
            self.latestPredictedPeakCelsius = reportedPeak
        }

        // 3. Cálculo de RPM autónomas
        let range = max(0, safeMaxRPM - safeMinRPM)
        let workloadFloor = safeMinRPM + range * filteredWorkload.category.targetPreRampFraction

        // An uncertain forecast can add less preventive demand, while the
        // measured temperature, workload floor and emergency paths retain
        // their independent influence.
        let confidenceAdjustedPeak = max(safeTemp,
            safeTemp + (smoothedPeak - safeTemp) * validatedConfidence)
        let neuralDemandFactor = min(max((confidenceAdjustedPeak - 55.0) / 40.0, 0.0), 1.0)
        let neuralRPM = safeMinRPM + range * neuralDemandFactor

        var rawTarget = min(max(workloadFloor, neuralRPM), safeMaxRPM)

        // 4. Integración con el Estado Térmico Nativo de macOS (Apple Silicon Kernel Telemetry)
        switch systemThermalPressure {
        case .serious:
            // macOS advierte de estrangulamiento térmico inminente: pre-rampear +15% de régimen preventivo
            let thermalPressureBoost = range * 0.15
            rawTarget = max(rawTarget, safeMinRPM + thermalPressureBoost)
        case .critical:
            // Emergencia térmica reportada por el kernel: máximas RPM solicitadas
            rawTarget = safeMaxRPM
        case .nominal, .fair:
            break
        @unknown default:
            break
        }

        // Factor de Batería (ahorro acústico a menos que sea crítico o haya presión térmica)
        if isOnBattery && safeTemp < 80.0 && systemThermalPressure != .serious && systemThermalPressure != .critical {
            rawTarget = safeMinRPM + (rawTarget - safeMinRPM) * 0.88
        }

        // SALVAGUARDA FÍSICA: Si la temperatura supera 93°C, máximas RPM solicitadas
        let isCriticalTemperature = safeTemp >= 93.0 || (cpuTemp.isFinite && cpuTemp >= 95.0)
        if isCriticalTemperature {
            rawTarget = safeMaxRPM
        }

        let clampedTarget = min(max(rawTarget, safeMinRPM), safeMaxRPM)

        // Suavizado acústico de RPM (en emergencias o calor crítico, respuesta inmediata)
        let isEmergency = systemThermalPressure == .critical || isCriticalTemperature
        let rpmAlpha = isEmergency ? 1.0 : (systemThermalPressure == .serious ? 0.60 : 0.35)
        let prevRPM = smoothedTargetRPM ?? clampedTarget
        let finalTarget = min(max(rpmAlpha * clampedTarget + (1.0 - rpmAlpha) * prevRPM,
            safeMinRPM), safeMaxRPM)
        self.smoothedTargetRPM = finalTarget

        let pressureNote: String
        switch systemThermalPressure {
        case .serious: pressureNote = " · Presión SO: Moderada/Seria"
        case .critical: pressureNote = " · Presión SO: Crítica (Máxima Potencia)"
        default: pressureNote = ""
        }

        let explanation = "🧠 IA Autónomo (\(filteredWorkload.category.rawValue)): \(filteredWorkload.primaryProcessName) · Pico estimado \(Int(reportedPeak))°C · RPM Preventivas: \(Int(finalTarget))\(pressureNote)"

        return (finalTarget, reportedPeak, explanation)
    }

    public func trainNetwork(
        startTemp: Double,
        cpuTemp: Double,
        gpuTemp: Double,
        cpuUsage: Double,
        durationSeconds: Double,
        observedPeak: Double,
        isOnBattery: Bool,
        hourOfDay: Int? = nil,
        workloadFraction: Double? = nil
    ) {
        guard startTemp.isFinite, observedPeak.isFinite, observedPeak > 30.0 else { return }

        let hour = hourOfDay ?? Calendar.current.component(.hour, from: Date())
        let features = ThermalNeuralNetwork.extractFeatures(
            startTemp: startTemp,
            cpuTemp: cpuTemp,
            gpuTemp: gpuTemp,
            cpuUsage: cpuUsage,
            durationSeconds: durationSeconds,
            hourOfDay: hour,
            isOnBattery: isOnBattery,
            workloadFraction: workloadFraction ?? currentWorkload?.category.targetPreRampFraction ?? 0.5
        )
        neuralNetwork.train(features: features, targetTempCelsius: observedPeak)
        invalidateInferenceCache()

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
        guard persistenceEnabled, neuralNetwork.isHealthy else { return }
        do {
            let data = try JSONEncoder().encode(neuralNetwork)
            let url = saveURL
            if !replacesBackupAfterReset,
               let previous = try? NeuralModelPersistencePolicy.readValidatedSnapshot(from: url) {
                try previous.data.write(to: backupURL, options: .atomic)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: backupURL.path
                )
            }
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )
            if replacesBackupAfterReset || (try? NeuralModelPersistencePolicy.readValidatedSnapshot(from: backupURL)) == nil {
                try data.write(to: backupURL, options: .atomic)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: backupURL.path
                )
            }
            replacesBackupAfterReset = false
        } catch {
            AppLogger.learning.error("Error saving neural weights: \(error.localizedDescription)")
        }
    }

    private func loadNeuralWeights() {
        guard persistenceEnabled else { return }
        if FileManager.default.fileExists(atPath: saveURL.path) {
            do {
                self.neuralNetwork = try NeuralModelPersistencePolicy.readValidatedSnapshot(from: saveURL).model
                return
            } catch {
                AppLogger.learning.error("Corrupted neural weights detected, quarantining...")
                quarantineCorruptedWeights()
            }
        }

        if let recovered = try? NeuralModelPersistencePolicy.readValidatedSnapshot(from: backupURL) {
            self.neuralNetwork = recovered.model
            saveNeuralWeights()
            return
        }

        // Modelo incluido opcional, validado por esquema; no implica calibración de todos los chips
        if storageDirectoryOverride == nil,
           let bundledURL = Bundle.main.url(forResource: "neural_weights", withExtension: "json"),
           let bundled = try? NeuralModelPersistencePolicy.readValidatedSnapshot(from: bundledURL) {
            self.neuralNetwork = bundled.model
            saveNeuralWeights()
            return
        }

        self.neuralNetwork = ThermalNeuralNetwork()
    }

    private func quarantineCorruptedWeights() {
        let timestamp = Int(Date().timeIntervalSince1970)
        let quarantineURL = appSupportDir.appendingPathComponent("neural_weights_corrupted_\(timestamp)_\(UUID().uuidString).json")
        do {
            // Move the original rather than reading/copying it again. Preserve
            // it in place if quarantine fails instead of discarding evidence.
            try FileManager.default.moveItem(at: saveURL, to: quarantineURL)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: quarantineURL.path
            )
        } catch {
            AppLogger.learning.error("Could not quarantine neural weights: \(error.localizedDescription, privacy: .private)")
        }
    }
}
