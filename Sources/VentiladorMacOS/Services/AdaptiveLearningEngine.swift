// AdaptiveLearningEngine.swift
// VentiladorMacOS — motor estadístico de aprendizaje adaptativo local.
//
// Aprende el comportamiento térmico del procesador por cada aplicación,
// calcula pre-rampas predictivas y auto-ajusta las ganancias del controlador PID.

import Foundation
import Combine
import SwiftUI
import UniformTypeIdentifiers
import VentiladorSMCCore
import VentiladorXPCProtocol

// MARK: - Perfil Térmico por Aplicación

struct AppThermalProfile: Identifiable, Codable {
    var id: String // bundleID
    var displayName: String
    var confidence: Double // 0..1
    var avgPeakTemp: Double
    var recommendedPreRampRPM: Double
    var observationCount: Int
    var avgRPMNeeded: Double
    var avgTimeToHeat: Double // segundos
    var avgHeatingRate: Double // °C / min
    var comboMultipliers: [String: Double] // bundleID -> multiplicador
    var heatingByHourOfDay: [Int: Double] // hora -> tasa promedio
    var lastSeen: Date
    var avgCPUUsage: Double = 0.0          // NUEVO v2.1: carga CPU promedio (0..1)
    var thermalSustainRatio: Double = 0.40 // NUEVO v2.1: ratio de sostenimiento

    private enum CodingKeys: String, CodingKey {
        case id, displayName, confidence, avgPeakTemp, recommendedPreRampRPM, observationCount
        case avgRPMNeeded, avgTimeToHeat, avgHeatingRate, comboMultipliers, heatingByHourOfDay, lastSeen
        case avgCPUUsage, thermalSustainRatio
    }

    var heatCategoryColor: Color {
        switch avgPeakTemp {
        case ..<60: return .green
        case 60..<75: return .orange
        default:      return .red
        }
    }

    /// Inicializador base para un perfil que empezará con observaciones reales.
    init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
        self.confidence = 0.0
        self.avgPeakTemp = 40.0
        self.recommendedPreRampRPM = 2000.0
        self.observationCount = 0
        self.avgRPMNeeded = 2000.0
        self.avgTimeToHeat = 0.0
        self.avgHeatingRate = 0.1
        self.comboMultipliers = [:]
        self.heatingByHourOfDay = [:]
        self.lastSeen = Date()
        self.avgCPUUsage = 0.0
        self.thermalSustainRatio = 0.40
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        confidence = try container.decode(Double.self, forKey: .confidence)
        avgPeakTemp = try container.decode(Double.self, forKey: .avgPeakTemp)
        recommendedPreRampRPM = try container.decode(Double.self, forKey: .recommendedPreRampRPM)
        observationCount = try container.decode(Int.self, forKey: .observationCount)
        avgRPMNeeded = try container.decode(Double.self, forKey: .avgRPMNeeded)
        avgTimeToHeat = try container.decode(Double.self, forKey: .avgTimeToHeat)
        avgHeatingRate = try container.decode(Double.self, forKey: .avgHeatingRate)
        comboMultipliers = try container.decode([String: Double].self, forKey: .comboMultipliers)
        heatingByHourOfDay = try container.decode([Int: Double].self, forKey: .heatingByHourOfDay)
        lastSeen = try container.decode(Date.self, forKey: .lastSeen)
        // Earlier profiles predate these two additive metrics. Preserve their
        // observed data; the same semantic validators still apply after decoding.
        avgCPUUsage = try container.decodeIfPresent(Double.self, forKey: .avgCPUUsage) ?? 0
        thermalSustainRatio = try container.decodeIfPresent(Double.self, forKey: .thermalSustainRatio) ?? 0.40
    }
}

// MARK: - Predicción Térmica Activa

struct ThermalPrediction {
    var bundleID: String
    var appName: String
    var recommendedPreRampRPM: Double
    var expectedPeakTemp: Double
    var predictionHorizon: TimeInterval
    var confidence: Double
    var isComboEffect: Bool
    var comboPartnerName: String?
    var observationCount: Int
    var modelConfidence: Double
    var explanation: String

    var isGamingOrTranslation: Bool {
        let lowerID = bundleID.lowercased()
        let lowerName = appName.lowercased()
        let gamingKeywords = [
            "crossover", "wineloader", "parallels", "whisky", "wine",
            "portingkit", "steam", "epicgames", "retroarch", "ppsspp",
            "rpcs3", "pcsx2", "dolphin", "ryujinx", "unity", "unreal",
            "halocampaign", "007firstlight", "shadercommander", "007sc",
            "d3dmetal", "dxmt", "dxvk", "gptk", "gameportingtoolkit",
            "heroic", "shadermap", "game"
        ]
        return gamingKeywords.contains(where: { lowerID.contains($0) || lowerName.contains($0) })
    }

    var shouldActNow: Bool {
        if isGamingOrTranslation {
            return confidence >= 0.15 || observationCount >= 1
        }
        return confidence >= 0.30 && observationCount >= 3
    }

    var confidenceLabel: String {
        switch confidence {
        case ..<0.30: return "Aprendiendo"
        case 0.30..<0.60: return "Moderado"
        case 0.60..<0.90: return "Alto"
        default:          return "Experto"
        }
    }
}

enum PredictiveCoolingPolicy {
    static func clampedRPM(
        _ requestedRPM: Double,
        minimumRPM: Double,
        maximumRPM: Double
    ) -> Double {
        let safeMinimum = minimumRPM.isFinite ? max(minimumRPM, 0) : 0
        let safeMaximum = maximumRPM.isFinite
            ? max(maximumRPM, safeMinimum)
            : safeMinimum
        guard requestedRPM.isFinite else { return safeMinimum }
        return min(max(requestedRPM, safeMinimum), safeMaximum)
    }

    static func budgetedRPM(
        _ requestedRPM: Double,
        minimumRPM: Double,
        maximumRPM: Double,
        budgetFraction: Double
    ) -> Double {
        let clamped = clampedRPM(
            requestedRPM,
            minimumRPM: minimumRPM,
            maximumRPM: maximumRPM
        )
        let fraction = budgetFraction.isFinite
            ? min(max(budgetFraction, 0), 1)
            : 1
        let safeMinimum = clampedRPM(
            minimumRPM,
            minimumRPM: minimumRPM,
            maximumRPM: maximumRPM
        )
        return safeMinimum + max(0, clamped - safeMinimum) * fraction
    }
}

// MARK: - Visible learning activity

/// Keeps continuous workloads from looking permanently stalled. A demanding
/// app can stay open for hours, so the engine turns that stream into bounded,
/// real observation windows instead of waiting for the process to disappear.
enum AdaptiveObservationPolicy {
    static let minimumDuration: TimeInterval = 15
    static let continuousCheckpointInterval = ThermalEvaluationPolicy.horizon
    static let maximumObservationGap = ThermalEvaluationPolicy.maximumGap
    // Predictions describe a future observation window, never the elapsed
    // age of a workload. Short observations retain their actual duration.
    static let predictionHorizon: TimeInterval = continuousCheckpointInterval

    static func shouldCheckpoint(duration: TimeInterval) -> Bool {
        duration.isFinite && duration >= continuousCheckpointInterval
    }

    static func progressToNextCheckpoint(duration: TimeInterval) -> Double {
        guard duration.isFinite, duration > 0 else { return 0 }
        return min(max(duration / continuousCheckpointInterval, 0), 1)
    }
}

struct AdaptiveLearningActivity: Equatable, Sendable {
    var appNames: [String] = []
    var longestObservationDuration: TimeInterval = 0
    var progressToNextCheckpoint: Double = 0

    static let idle = AdaptiveLearningActivity()

    var isObserving: Bool { !appNames.isEmpty }

    var secondsUntilNextCheckpoint: TimeInterval {
        guard isObserving else { return 0 }
        return max(
            AdaptiveObservationPolicy.continuousCheckpointInterval - longestObservationDuration,
            0
        )
    }
}

enum LearningTimelineEventKind: String, Codable, Sendable {
    case observation
    case prediction
    case control
    case recovery
}

/// A small, local audit trail that makes the smart engine's progress and
/// control influence visible without recording documents or window content.
struct LearningTimelineEvent: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let kind: LearningTimelineEventKind
    let appName: String?
    let title: String
    let detail: String
    let temperature: Double?
    let rpm: Double?
    let sampleCount: Int?
    let confidence: Double?
    let profileName: String?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: LearningTimelineEventKind,
        appName: String? = nil,
        title: String,
        detail: String,
        temperature: Double? = nil,
        rpm: Double? = nil,
        sampleCount: Int? = nil,
        confidence: Double? = nil,
        profileName: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.appName = appName
        self.title = title
        self.detail = detail
        self.temperature = temperature
        self.rpm = rpm
        self.sampleCount = sampleCount
        self.confidence = confidence
        self.profileName = profileName
    }

    var localizedDetail: String {
        switch kind {
        case .observation:
            guard let sampleCount, let temperature, let rpm else { return detail.localized }
            return "Muestra %d · pico %@ °C · promedio %d RPM".localized(
                sampleCount,
                String(format: "%.1f", temperature),
                rpm.safeInt
            )
        case .prediction:
            guard let temperature, let rpm, let confidence else { return detail.localized }
            return "Espera %@ °C · pre-rampa %d RPM · confianza %d %%".localized(
                String(format: "%.1f", temperature),
                rpm.safeInt,
                Int(min(max(confidence, 0), 1) * 100)
            )
        case .control:
            guard let profileName, let rpm, let confidence else { return detail.localized }
            return "%@ · objetivo %d RPM · confianza %d %%".localized(
                profileName.localized,
                rpm.safeInt,
                Int(min(max(confidence, 0), 1) * 100)
            )
        case .recovery:
            return detail.localized
        }
    }
}

// MARK: - Rendimiento del Controlador PID

class PIDPerformanceTracker: ObservableObject, Codable {
    static let minimumEvaluatedCycles = 10
    static let maximumEvaluatedCycles = 1_000_000

    var undershotCycles: Int = 0
    var overshotCycles: Int = 0
    var criticalCycles: Int = 0
    var totalCycles: Int = 0
    var kpBias: Double = 0.0
    var kdBias: Double = 0.0

    var isValid: Bool {
        (0...Self.maximumEvaluatedCycles).contains(totalCycles) &&
        [undershotCycles, overshotCycles, criticalCycles].allSatisfy { (0...totalCycles).contains($0) } &&
        kpBias.isFinite && (-0.015...0.02).contains(kpBias) &&
        kdBias.isFinite && (-0.05...0.15).contains(kdBias)
    }

    var hasSufficientData: Bool {
        totalCycles >= Self.minimumEvaluatedCycles
    }

    var performanceScore: Double {
        guard hasSufficientData else { return 0.0 }
        let penalties = Double(undershotCycles) * 0.05 + Double(overshotCycles) * 0.02 + Double(criticalCycles) * 0.20
        return max(0.0, 1.0 - penalties / Double(totalCycles))
    }

    var statusDescription: String {
        guard hasSufficientData else { return "Datos insuficientes" }
        let score = performanceScore
        if score > 0.85 { return "Excelente" }
        if score > 0.65 { return "Aceptable" }
        return "Bajo Enfriamiento"
    }

    var statusColor: Color {
        guard hasSufficientData else { return .secondary }
        let score = performanceScore
        if score > 0.85 { return .green }
        if score > 0.65 { return .orange }
        return .red
    }

    enum CodingKeys: String, CodingKey {
        case undershotCycles
        case overshotCycles
        case criticalCycles
        case totalCycles
        case kpBias
        case kdBias
    }
}

// MARK: - Motor de aprendizaje local

@MainActor
final class AdaptiveLearningEngine: ObservableObject {

    @Published var isEnabled: Bool = true {
        didSet {
            guard !isLoadingSavedData else { return }
            if !isEnabled {
                discardActiveObservations(evaluationReason: .disabled)
            }
            guard persistenceEnabled else { return }
            preferences.set(isEnabled, forKey: "adaptiveLearningEnabled")
            saveToDisk(immediate: true)
        }
    }

    @Published var activePrediction: ThermalPrediction? = nil
    @Published var sortedProfiles: [AppThermalProfile] = []
    @Published var pidTracker = PIDPerformanceTracker()
    @Published private(set) var thermalRegressor = OnlineThermalRegressor()
    @Published public private(set) var neuralBrain: ThermalNeuralBrain
    @Published private(set) var learningActivity = AdaptiveLearningActivity.idle
    @Published private(set) var recentEvents: [LearningTimelineEvent] = []
    @Published private(set) var lastSavedAt: Date?
    @Published private(set) var hasLearningBackup = false
    @Published private(set) var recoveredFromBackup = false
    @Published private(set) var persistenceIssue: String?
    @Published private(set) var evaluationSnapshot: ThermalEvaluationSnapshot = .empty

    var profiledAppCount: Int {
        return sortedProfiles.count
    }

    var totalSessionsLearned: Int {
        return sortedProfiles.reduce(0) { $0 + $1.observationCount }
    }

    var mostRecentlyLearnedProfile: AppThermalProfile? {
        sortedProfiles.max { $0.lastSeen < $1.lastSeen }
    }

    var kpAdjustment: Double {
        return isEnabled ? pidTracker.kpBias : 0.0
    }

    var kdAdjustment: Double {
        return isEnabled ? pidTracker.kdBias : 0.0
    }

    var modelSampleCount: Int { thermalRegressor.sampleCount }
    var modelConfidence: Double { thermalRegressor.confidence }
    var modelRMSECelsius: Double? { thermalRegressor.rootMeanSquaredErrorCelsius }
    var modelMAECelsius: Double? { thermalRegressor.meanAbsoluteErrorCelsius }
    var modelBiasCelsius: Double? { thermalRegressor.signedBiasCelsius }
    var modelValidatedConfidence: Double { thermalRegressor.validatedConfidence }
    var neuralConfidencePercent: Int { neuralBrain.neuralConfidencePercent }
    var neuralValidatedConfidencePercent: Int { Int(neuralBrain.neuralNetwork.validatedConfidence * 100) }

    // Monitoreo temporal de sesiones activas en ejecución
    private struct ActiveSession {
        let bundleID: String
        let displayName: String
        let startTime: Date
        // Checkpoints renew the observation window, but sustained heat keeps
        // accumulating until the workload actually ends or telemetry is lost.
        let workloadStartTime: Date
        let startTemp: Double
        let minRPM: Double
        let maxRPM: Double
        var peakTemp: Double
        var rpmSum: Double
        var rpmSamplesCount: Int
        var cpuUsageSum: Double
        var cpuUsageSamplesCount: Int
    }

    /// The predictors model the whole Mac. Concurrent application profiles
    /// share this evidence, rather than replaying it once per application.
    private struct GlobalThermalObservation {
        let startTime: Date
        let startTemp: Double
        let initialCPUTemperature: Double?
        let initialGPUTemperature: Double?
        let initialWorkloadFraction: Double
        let initialCPUUsage: Double
        let initiallyOnBattery: Bool
        let hourOfDay: Int
        var peakTemp: Double
        var observedThrough: Date

        var targetAt: Date { startTime.addingTimeInterval(AdaptiveObservationPolicy.predictionHorizon) }
    }

    private var activeSessions: [String: ActiveSession] = [:]
    private var activeGlobalObservation: GlobalThermalObservation?
    private var lastObservationDate: Date?
    private var isLoadingSavedData = false
    private let storageDirectoryOverride: URL?
    private let preferences: UserDefaults
    private let persistenceEnabled: Bool
    private let evaluationService: ThermalEvaluationService
    private var lastPredictionEventSignature: String?
    private var lastControlEventSignature: String?
    private var lastControlEventDate = Date.distantPast

    private var saveURL: URL {
        let appSupport: URL
        if let storageDirectoryOverride {
            appSupport = storageDirectoryOverride
        } else {
            let paths = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            appSupport = paths[0].appendingPathComponent("VentiladorMacOS", isDirectory: true)
        }
        try? FileManager.default.createDirectory(
            at: appSupport,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: appSupport.path)
        return appSupport.appendingPathComponent("learning_profiles.json")
    }

    private var backupURL: URL {
        saveURL.appendingPathExtension("backup")
    }

    // MARK: - Init

    init(
        storageDirectory: URL? = nil,
        preferences: UserDefaults = .standard,
        persistenceEnabled: Bool = true
    ) {
        self.storageDirectoryOverride = storageDirectory
        self.preferences = preferences
        self.persistenceEnabled = persistenceEnabled
        self.evaluationService = ThermalEvaluationService(
            storageDirectory: storageDirectory, persistenceEnabled: persistenceEnabled
        )
        self.neuralBrain = ThermalNeuralBrain(persistenceEnabled: persistenceEnabled, storageDirectory: storageDirectory)

        // The loading guard must be active before assigning the @Published
        // preference. Otherwise its observer can overwrite the saved model
        // with an empty snapshot before loadFromDisk() gets a chance to read it.
        isLoadingSavedData = true
        self.isEnabled = persistenceEnabled
            ? (preferences.object(forKey: "adaptiveLearningEnabled") as? Bool ?? true)
            : true
        if persistenceEnabled {
            loadFromDisk()
        }
        isLoadingSavedData = false
        evaluationService.onSnapshot = { [weak self] snapshot in
            self?.evaluationSnapshot = snapshot
        }
    }

    // MARK: - API Pública

    /// Historical prediction outcomes are a separate, passive data set. They
    /// never update the optimizer, model confidence or hardware controller.
    func refreshEvaluation(now: Date = Date()) async {
        await evaluationService.refresh(now: now)
    }

    func exportEvaluationJSON(now: Date = Date()) async throws -> Data {
        try await evaluationService.exportJSON(now: now)
    }

    func resetAll() {
        evaluationService.reset()
        sortedProfiles = []
        pidTracker = PIDPerformanceTracker()
        thermalRegressor = OnlineThermalRegressor()
        neuralBrain.resetLearning()
        activePrediction = nil
        activeSessions = [:]
        activeGlobalObservation = nil
        lastObservationDate = nil
        learningActivity = .idle
        recentEvents = []
        lastPredictionEventSignature = nil
        lastControlEventSignature = nil
        replacesBackupAfterReset = true
        saveToDisk(immediate: true)
    }

    func resetProfile(bundleID: String) {
        evaluationService.discard(reason: .reset)
        sortedProfiles.removeAll { $0.id == bundleID }
        activeSessions.removeValue(forKey: bundleID)
        if activeSessions.isEmpty { activeGlobalObservation = nil }
        if activePrediction?.bundleID == bundleID {
            activePrediction = nil
        }
        replacesBackupAfterReset = true
        saveToDisk(immediate: true)
    }

    /// Deterministic, hardware-isolated content used only by `--ui-preview` so
    /// visual checks exercise the same learning health and timeline UI.
    func configurePreviewLearningData(now: Date = Date()) {
        evaluationService.reset(now: now)
        activeSessions = [:]
        activeGlobalObservation = nil
        lastObservationDate = nil
        activePrediction = nil
        learningActivity = .idle
        persistenceIssue = nil
        recoveredFromBackup = false
        thermalRegressor = .previewModel()
        neuralBrain.configurePreviewState()
        pidTracker = PIDPerformanceTracker()
        pidTracker.undershotCycles = 4
        pidTracker.overshotCycles = 2
        pidTracker.criticalCycles = 0
        pidTracker.totalCycles = 240
        pidTracker.kpBias = 0.003
        pidTracker.kdBias = 0.020

        var profile = AppThermalProfile(id: "com.example.renderer", displayName: "Render Studio")
        profile.observationCount = 6
        profile.confidence = 0.6
        profile.avgPeakTemp = 78.4
        profile.recommendedPreRampRPM = 3_850
        profile.avgRPMNeeded = 3_620
        profile.avgTimeToHeat = 245
        profile.avgHeatingRate = 3.8
        profile.avgCPUUsage = 0.72
        profile.lastSeen = now.addingTimeInterval(-180)
        sortedProfiles = [profile]
        lastSavedAt = now.addingTimeInterval(-45)
        hasLearningBackup = true
        recentEvents = [
            LearningTimelineEvent(
                timestamp: now.addingTimeInterval(-300),
                kind: .observation,
                appName: profile.displayName,
                title: "Observación guardada",
                detail: "Muestra 6 · pico 78.4 °C · promedio 3620 RPM",
                temperature: 78.4,
                rpm: 3_620,
                sampleCount: 6
            ),
            LearningTimelineEvent(
                timestamp: now.addingTimeInterval(-150),
                kind: .prediction,
                appName: profile.displayName,
                title: "Predicción preparada",
                detail: "Espera 79.1 °C · pre-rampa 3850 RPM · confianza 60 %",
                temperature: 79.1,
                rpm: 3_850,
                confidence: 0.6
            ),
            LearningTimelineEvent(
                timestamp: now.addingTimeInterval(-60),
                kind: .control,
                appName: profile.displayName,
                title: "Decisión inteligente aplicada",
                detail: "Equilibrado · objetivo 3950 RPM · confianza 60 %",
                temperature: 71.2,
                rpm: 3_950,
                confidence: 0.6,
                profileName: "Equilibrado"
            )
        ]
    }

    /// Método principal llamado en cada ciclo del sondeo térmico.
    func update(
        activeBundleIDs: [String],
        appNames: [String: String],
        currentTemp: Double,
        currentRPM: Double,
        minRPM: Double,
        maxRPM: Double,
        isOnBattery: Bool,
        isControllerActive: Bool,
        cpuTemperature: Double? = nil,
        gpuTemperature: Double? = nil,
        thermalSlopePerSecond: Double = 0,
        now: Date = Date(),
        cpuUsageOverride: Double? = nil,
        workloadCPUFraction: Double? = nil,
        maxProcessRSSMB: Double = 0,
        gpuWorkloadEvidence: Bool = false
    ) {
        guard isEnabled else {
            if activePrediction != nil {
                activePrediction = nil
            }
            if learningActivity != .idle {
                learningActivity = .idle
            }
            return
        }

        guard ThermalSignalPolicy.validTemperatureRange.contains(currentTemp),
              FanRPMRangePolicy.isValid(minimumRPM: minRPM, maximumRPM: maxRPM),
              SMCKit.isValidFanSpeed(currentRPM), now.timeIntervalSince1970.isFinite else {
            discardActiveObservations(evaluationReason: .invalidTelemetry, now: now)
            return
        }
        if let previous = lastObservationDate {
            let elapsed = now.timeIntervalSince(previous)
            if elapsed < 0 || elapsed > AdaptiveObservationPolicy.maximumObservationGap {
                discardActiveObservations(
                    evaluationReason: elapsed < 0 ? .clockReversal : .observationGap, now: now
                )
            }
        }
        // A window labeled with its initial power source cannot include heat
        // observed after connecting or disconnecting the charger. Keep completed
        // learning, but discard partial labels before adding the transition sample.
        if let observation = activeGlobalObservation, observation.initiallyOnBattery != isOnBattery {
            discardActiveObservations(evaluationReason: .powerSourceChanged, now: now)
        }
        lastObservationDate = now

        let cpuUsage = cpuUsageOverride ?? SystemLoadReader.cpuUsageDelta()
        guard cpuUsage.isFinite, (0...1).contains(cpuUsage) else {
            discardActiveObservations(evaluationReason: .invalidTelemetry, now: now)
            return
        }
        let cpu = cpuTemperature.flatMap { ThermalSignalPolicy.validTemperatureRange.contains($0) ? $0 : nil }
        let gpu = gpuTemperature.flatMap { ThermalSignalPolicy.validTemperatureRange.contains($0) ? $0 : nil }
        let evaluationEvidence: ThermalEvaluationNeuralEvidence?
        let captureReason: ThermalEvaluationCaptureReason?
        if let cpu, let gpu {
            evaluationService.observe(temperature: currentTemp, isOnBattery: isOnBattery, now: now)
            _ = neuralBrain.processTelemetry(
                activeBundleIDs: activeBundleIDs, appNames: appNames, currentTemp: currentTemp,
                cpuTemp: cpu, gpuTemp: gpu, cpuUsage: cpuUsage,
                predictionHorizon: AdaptiveObservationPolicy.predictionHorizon,
                isOnBattery: isOnBattery, minRPM: minRPM, maxRPM: maxRPM,
                thermalSlopePerSecond: thermalSlopePerSecond, workloadCPUFraction: workloadCPUFraction,
                maxProcessRSSMB: maxProcessRSSMB, gpuWorkloadEvidence: gpuWorkloadEvidence,
                now: now
            )
            // Freeze the neural source before the current update may train a
            // completed historical window. The outcome still lies in the future.
            captureReason = evaluationService.needsForecast ? ThermalEvaluationPolicy.captureReason(
                temperature: currentTemp, slopePerSecond: thermalSlopePerSecond,
                hasActiveWorkload: !activeBundleIDs.isEmpty) : nil
            evaluationEvidence = captureReason == nil ? nil : neuralBrain.evaluationEvidence(initialTemperature: currentTemp)
        } else {
            evaluationService.discard(reason: .invalidTelemetry, now: now)
            neuralBrain.resetTelemetry()
            evaluationEvidence = nil
            captureReason = nil
        }
        let workloadFraction = neuralBrain.currentWorkload?.category.targetPreRampFraction ?? 0.5

        updateGlobalObservation(
            isObserving: !activeBundleIDs.isEmpty, currentTemp: currentTemp,
            cpuTemperature: cpu, gpuTemperature: gpu, cpuUsage: cpuUsage,
            workloadFraction: workloadFraction, isOnBattery: isOnBattery, now: now
        )

        // 1. Gestionar sesiones activas
        for bundleID in activeBundleIDs {
            if activeSessions[bundleID] == nil {
                activeSessions[bundleID] = ActiveSession(
                    bundleID: bundleID,
                    displayName: appNames[bundleID] ?? bundleID,
                    startTime: now,
                    workloadStartTime: now,
                    startTemp: currentTemp,
                    minRPM: minRPM,
                    maxRPM: maxRPM,
                    peakTemp: currentTemp,
                    rpmSum: currentRPM,
                    rpmSamplesCount: 1,
                    cpuUsageSum: cpuUsage,
                    cpuUsageSamplesCount: 1
                )
                let displayName = appNames[bundleID] ?? bundleID
                AppLogger.learning.info("Local learning session started: \(displayName, privacy: .private)")
            } else if var session = activeSessions[bundleID] {
                session.peakTemp = max(session.peakTemp, currentTemp)
                session.rpmSum += currentRPM
                session.rpmSamplesCount += 1
                session.cpuUsageSum += cpuUsage
                session.cpuUsageSamplesCount += 1
                activeSessions[bundleID] = session
            }
        }

        // Finalizar sesiones cerradas
        var finishedIDs: [String] = []
        for bundleID in activeSessions.keys {
            if !activeBundleIDs.contains(bundleID) {
                finishedIDs.append(bundleID)
            }
        }

        for bundleID in finishedIDs {
            if let session = activeSessions[bundleID] {
                completeSession(session, endingAt: now)
                activeSessions.removeValue(forKey: bundleID)
            }
        }

        // Long-running apps used to remain pending until their CPU load fell
        // below the detector threshold. Persist a genuine thermal observation
        // every five minutes and immediately continue with a fresh window.
        let checkpointIDs = activeSessions.compactMap { bundleID, session in
            AdaptiveObservationPolicy.shouldCheckpoint(
                duration: now.timeIntervalSince(session.startTime)
            ) ? bundleID : nil
        }
        for bundleID in checkpointIDs {
            guard let session = activeSessions[bundleID] else { continue }
            completeSession(session, endingAt: now)
            activeSessions[bundleID] = ActiveSession(
                bundleID: bundleID,
                displayName: appNames[bundleID] ?? session.displayName,
                startTime: now,
                workloadStartTime: session.workloadStartTime,
                startTemp: currentTemp,
                minRPM: minRPM,
                maxRPM: maxRPM,
                peakTemp: currentTemp,
                rpmSum: currentRPM,
                rpmSamplesCount: 1,
                cpuUsageSum: cpuUsage,
                cpuUsageSamplesCount: 1
            )
        }

        publishLearningActivity(now: now)

        // 2. Actualizar predicciones activas y telemetría neuronal autónoma
        updatePredictions(
            activeBundleIDs: activeBundleIDs,
            currentTemp: currentTemp,
            currentCPUUsage: cpuUsage,
            minRPM: minRPM,
            maxRPM: maxRPM,
            isOnBattery: isOnBattery,
            now: now
        )

        if let evidence = evaluationEvidence, let captureReason {
            let visiblePrediction = activePrediction.flatMap { $0.shouldActNow ? $0 : nil }
            let regressionFeatures = visiblePrediction.map { _ in
                OnlineThermalRegressor.features(
                    startTemperature: currentTemp, cpuUsage: cpuUsage,
                    expectedDuration: AdaptiveObservationPolicy.predictionHorizon,
                    hourOfDay: Calendar.current.component(.hour, from: now)
                )
            }
            evaluationService.issue(ThermalEvaluationForecast(
                id: UUID(), issuedAt: now, horizon: ThermalEvaluationPolicy.horizon,
                initialTemperature: currentTemp, isOnBattery: isOnBattery,
                workloadCategory: evidence.workloadCategory, neuralFeatures: evidence.features,
                regressionFeatures: regressionFeatures, neuralPredictedPeak: evidence.predictedPeak,
                displayedNeuralPeak: evidence.displayedPeak,
                combinedPredictedPeak: visiblePrediction?.expectedPeakTemp,
                combinedProfileID: visiblePrediction?.bundleID, neuralModelIdentity: evidence.modelIdentity,
                neuralTrainingSampleCount: evidence.trainingSampleCount,
                regressionTrainingSampleCount: thermalRegressor.sampleCount, appVersion: AppMetadata.version,
                captureReason: captureReason
            ))
        }

        // 3. Ajustar ganancias únicamente cuando nuestro controlador realmente actúa.
        if isControllerActive {
            trackPIDPerformance(currentTemp: currentTemp, currentRPM: currentRPM, maxRPM: maxRPM)
        }
    }

    /// Finalizes useful partial observations before sleep or termination.
    /// Sessions shorter than the evidence threshold are deliberately ignored.
    func finishActiveObservations(at now: Date = Date()) {
        guard let lastObservationDate,
              now.timeIntervalSince1970.isFinite,
              (0...AdaptiveObservationPolicy.maximumObservationGap)
                .contains(now.timeIntervalSince(lastObservationDate)) else {
            discardActiveObservations(now: now)
            return
        }
        // Shutdown has no new thermal sample. End at the last observed instant
        // instead of extending a partial window through unobserved time.
        if let observation = activeGlobalObservation {
            completeGlobalObservation(observation, endingAt: lastObservationDate)
        }
        for session in activeSessions.values {
            completeSession(session, endingAt: lastObservationDate)
        }
        discardActiveObservations(now: now)
    }

    /// Power notifications can arrive twice while SMC polling is paused. End
    /// partial labels immediately, even if the next sample has the old source.
    func handlePowerSourceTransition(at now: Date = Date()) {
        discardActiveObservations(evaluationReason: .powerSourceChanged, now: now)
    }

    private func discardActiveObservations(
        evaluationReason: ThermalEvaluationDiscardReason = .lifecycle,
        now: Date = Date()
    ) {
        evaluationService.discard(reason: evaluationReason, now: now)
        activeSessions.removeAll()
        activeGlobalObservation = nil
        lastObservationDate = nil
        learningActivity = .idle
        activePrediction = nil
        neuralBrain.resetTelemetry()
    }

    /// Permite forzar la regeneración de predicciones al despertar del sueño u otros eventos
    func forceRegeneratePrediction(
        activeBundleIDs: [String],
        appNames: [String: String],
        currentTemp: Double,
        minRPM: Double,
        maxRPM: Double,
        isOnBattery: Bool = false
    ) {
        guard isEnabled, ThermalSignalPolicy.validTemperatureRange.contains(currentTemp),
              FanRPMRangePolicy.isValid(minimumRPM: minRPM, maximumRPM: maxRPM) else {
            activePrediction = nil
            return
        }
        updatePredictions(
            activeBundleIDs: activeBundleIDs,
            currentTemp: currentTemp,
            currentCPUUsage: 0,
            minRPM: minRPM,
            maxRPM: maxRPM,
            isOnBattery: isOnBattery
        )
    }

    // MARK: - Privados

    private func updateGlobalObservation(
        isObserving: Bool,
        currentTemp: Double,
        cpuTemperature: Double?,
        gpuTemperature: Double?,
        cpuUsage: Double,
        workloadFraction: Double,
        isOnBattery: Bool,
        now: Date
    ) {
        if var observation = activeGlobalObservation {
            let target = observation.targetAt
            if now <= target {
                observation.peakTemp = max(observation.peakTemp, currentTemp)
                observation.observedThrough = now
            }
            if now >= target {
                // A sample after the deadline can close a sufficiently covered
                // window, but its temperature belongs to the next window.
                let coverage = observation.observedThrough.timeIntervalSince(observation.startTime)
                    / AdaptiveObservationPolicy.predictionHorizon
                if coverage >= ThermalEvaluationPolicy.minimumCoverage {
                    completeGlobalObservation(observation, endingAt: target)
                }
                activeGlobalObservation = nil
            } else if !isObserving {
                completeGlobalObservation(observation, endingAt: now)
                activeGlobalObservation = nil
            } else {
                activeGlobalObservation = observation
            }
        }

        // Adding, removing or replacing an app during a continuous workload
        // does not end the global window. Only idle, checkpoint or lifecycle
        // boundaries do; adjacent windows share their boundary sample only.
        if isObserving && activeGlobalObservation == nil {
            activeGlobalObservation = GlobalThermalObservation(
                startTime: now, startTemp: currentTemp,
                initialCPUTemperature: cpuTemperature,
                initialGPUTemperature: gpuTemperature,
                initialWorkloadFraction: workloadFraction,
                initialCPUUsage: cpuUsage, initiallyOnBattery: isOnBattery,
                hourOfDay: Calendar.current.component(.hour, from: now), peakTemp: currentTemp,
                observedThrough: now
            )
        }
    }

    private func completeGlobalObservation(_ observation: GlobalThermalObservation, endingAt now: Date) {
        let duration = now.timeIntervalSince(observation.startTime)
        guard duration.isFinite, duration >= AdaptiveObservationPolicy.minimumDuration else { return }
        let features = OnlineThermalRegressor.features(
            startTemperature: observation.startTemp,
            cpuUsage: observation.initialCPUUsage,
            expectedDuration: duration,
            hourOfDay: observation.hourOfDay
        )
        thermalRegressor.train(features: features, observedPeakCelsius: observation.peakTemp)
        if let cpu = observation.initialCPUTemperature, let gpu = observation.initialGPUTemperature {
            neuralBrain.trainNetwork(
                startTemp: observation.startTemp, cpuTemp: cpu, gpuTemp: gpu,
                cpuUsage: observation.initialCPUUsage, durationSeconds: duration,
                observedPeak: observation.peakTemp, isOnBattery: observation.initiallyOnBattery,
                hourOfDay: observation.hourOfDay, workloadFraction: observation.initialWorkloadFraction
            )
        }
        saveToDisk()
    }

    private func completeSession(_ session: ActiveSession, endingAt now: Date) {
        let duration = now.timeIntervalSince(session.startTime)
        // Ignorar sesiones demasiado cortas (menos de 15 segundos)
        guard duration.isFinite, duration >= AdaptiveObservationPolicy.minimumDuration else { return }

        let peakTemp = session.peakTemp
        let avgRPM = session.rpmSamplesCount > 0 ? (session.rpmSum / Double(session.rpmSamplesCount)) : 0.0
        let heatingRate = (peakTemp - session.startTemp) / (duration / 60.0) // °C/min
        let avgCPU = session.cpuUsageSamplesCount > 0 ? (session.cpuUsageSum / Double(session.cpuUsageSamplesCount)) : 0.0

        var profile = sortedProfiles.first(where: { $0.id == session.bundleID }) ?? AppThermalProfile(
            id: session.bundleID,
            displayName: session.displayName
        )

        profile.observationCount = min(profile.observationCount + 1, 1_000_000)
        let count = Double(profile.observationCount)

        profile.avgPeakTemp = ((profile.avgPeakTemp * (count - 1)) + peakTemp) / count
        profile.avgRPMNeeded = ((profile.avgRPMNeeded * (count - 1)) + avgRPM) / count
        profile.avgTimeToHeat = ((profile.avgTimeToHeat * (count - 1)) + duration) / count
        profile.avgHeatingRate = ((profile.avgHeatingRate * (count - 1)) + max(0.1, heatingRate)) / count
        profile.avgCPUUsage = ((profile.avgCPUUsage * (count - 1)) + avgCPU) / count
        profile.lastSeen = now

        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: now)
        let oldRate = profile.heatingByHourOfDay[hour] ?? heatingRate
        profile.heatingByHourOfDay[hour] = (oldRate + heatingRate) / 2.0

        // Subir nivel de confianza (máximo 10 observaciones para llegar a Experto / 1.0)
        profile.confidence = min(1.0, Double(profile.observationCount) / 10.0)

        // Calcular demanda aprendida a partir del pico y de la velocidad real de
        // calentamiento. El SMC vuelve a limitar el resultado físicamente.
        let temperatureRisk = min(max((peakTemp - 52.0) / 40.0, 0), 1)
        let heatingRisk = min(max(heatingRate / 8.0, 0), 1)
        let inferredDemand = session.maxRPM * (0.22 + 0.53 * temperatureRisk + 0.20 * heatingRisk)
        let observedDemand = avgRPM > 0 ? avgRPM : inferredDemand
        let sessionRecommendation = PredictiveCoolingPolicy.clampedRPM(
            max(observedDemand, inferredDemand),
            minimumRPM: session.minRPM,
            maximumRPM: session.maxRPM
        )
        profile.recommendedPreRampRPM = (
            (profile.recommendedPreRampRPM * (count - 1)) + sessionRecommendation
        ) / count

        // Detectar efectos combinados
        let otherActive = activeSessions.keys.filter { $0 != session.bundleID }
        for otherID in otherActive {
            let currentMult = profile.comboMultipliers[otherID] ?? 1.0
            let multiplierChange = peakTemp > profile.avgPeakTemp ? 1.05 : 0.98
            profile.comboMultipliers[otherID] = max(1.0, min(1.5, currentMult * multiplierChange))
        }

        if let idx = sortedProfiles.firstIndex(where: { $0.id == session.bundleID }) {
            sortedProfiles[idx] = profile
        } else {
            sortedProfiles.append(profile)
        }

        sortedProfiles.sort { $0.avgPeakTemp > $1.avgPeakTemp }
        appendTimelineEvent(LearningTimelineEvent(
            timestamp: now,
            kind: .observation,
            appName: session.displayName,
            title: "Observación guardada",
            detail: "Muestra %d · pico %@ °C · promedio %d RPM".localized(
                profile.observationCount,
                String(format: "%.1f", peakTemp),
                avgRPM.safeInt
            ),
            temperature: peakTemp,
            rpm: avgRPM,
            sampleCount: profile.observationCount
        ))
        AppLogger.learning.info(
            "Learned local session for \(session.displayName, privacy: .private): peak=\(profile.avgPeakTemp) confidence=\(profile.confidence)"
        )
        saveToDisk()
    }

    private func publishLearningActivity(now: Date) {
        let sessions = activeSessions.values
        guard !sessions.isEmpty else {
            if learningActivity != .idle {
                learningActivity = .idle
            }
            return
        }

        let uniqueNames = Set(sessions.lazy.map(\.displayName))
        let names: [String]
        if uniqueNames.count == learningActivity.appNames.count,
           learningActivity.appNames.allSatisfy(uniqueNames.contains) {
            names = learningActivity.appNames
        } else {
            names = uniqueNames.sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
        }
        let longest = sessions.reduce(0.0) {
            max($0, now.timeIntervalSince($1.startTime))
        }
        let roundedLongest = longest.rounded(.down)
        let next = AdaptiveLearningActivity(
            appNames: names,
            longestObservationDuration: roundedLongest,
            progressToNextCheckpoint: AdaptiveObservationPolicy.progressToNextCheckpoint(
                duration: roundedLongest
            )
        )
        if learningActivity != next {
            learningActivity = next
        }
    }

    private func updatePredictions(
        activeBundleIDs: [String],
        currentTemp: Double,
        currentCPUUsage: Double,
        minRPM: Double,
        maxRPM: Double,
        isOnBattery: Bool,
        now: Date = Date()
    ) {
        guard !activeBundleIDs.isEmpty else {
            activePrediction = nil
            return
        }

        var mainProfile: AppThermalProfile? = nil
        var comboPartner: AppThermalProfile? = nil
        var comboMultiplier = 1.0

        for bundleID in activeBundleIDs {
            if let profile = sortedProfiles.first(where: { $0.id == bundleID }) {
                if mainProfile == nil || profile.avgPeakTemp > mainProfile!.avgPeakTemp {
                    mainProfile = profile
                }
            }
        }

        guard let profile = mainProfile else {
            activePrediction = nil
            return
        }

        // Buscar socio combo
        for otherID in activeBundleIDs {
            if otherID != profile.id {
                if let mult = profile.comboMultipliers[otherID], mult > 1.02 {
                    if comboPartner == nil || mult > comboMultiplier {
                        comboMultiplier = mult
                        comboPartner = sortedProfiles.first(where: { $0.id == otherID })
                    }
                }
            }
        }

        let features = OnlineThermalRegressor.features(
            startTemperature: currentTemp,
            cpuUsage: currentCPUUsage,
            expectedDuration: AdaptiveObservationPolicy.predictionHorizon,
            hourOfDay: Calendar.current.component(.hour, from: now)
        )
        let regressionPeak = thermalRegressor.predictCelsius(features: features)
        let regressionBlend = min(thermalRegressor.validatedConfidence * 0.40, 0.40)
        let learnedPeak = profile.avgPeakTemp * (1 - regressionBlend) + regressionPeak * regressionBlend

        let neuralPeak = neuralBrain.latestPredictedPeakCelsius
        let neuralBlend = neuralBrain.currentWorkload == nil ? 0 : min(neuralBrain.neuralNetwork.validatedConfidence * 0.40, 0.40)
        let fusedPeak = (1.0 - neuralBlend) * learnedPeak + neuralBlend * neuralPeak
        let expectedPeak = max(currentTemp, min(fusedPeak * comboMultiplier, 110.0))

        let liveHeatPressure = min(max((currentTemp - 50) / 38, 0), 1)
        let learnedRatePressure = min(max(profile.avgHeatingRate / 8, 0), 1)
        let batteryFactor = isOnBattery ? 0.90 : 1.0
        let adaptiveMultiplier = 0.82 + 0.18 * liveHeatPressure + 0.12 * learnedRatePressure
        let recommendedRPM = PredictiveCoolingPolicy.clampedRPM(
            profile.recommendedPreRampRPM * comboMultiplier * adaptiveMultiplier * batteryFactor,
            minimumRPM: minRPM,
            maximumRPM: maxRPM
        )

        let is3DTranslation = Self.is3DTranslationLayer(bundleID: profile.id, displayName: profile.displayName) ||
            (neuralBrain.currentWorkload?.category == .gaming3D)
        let effectiveConfidence = is3DTranslation ? max(profile.confidence, 0.75) : profile.confidence

        // Compensación por Saturación Térmica (Heat-Soak) tras carga continua prolongada (>8 min)
        let sessionDuration: TimeInterval
        if let session = activeSessions[profile.id] {
            sessionDuration = now.timeIntervalSince(session.workloadStartTime)
        } else {
            sessionDuration = 0
        }
        let heatSoakMultiplier: Double
        if is3DTranslation && sessionDuration > 480 {
            // El chasis de aluminio y heatpipes han alcanzado saturación pasiva
            let soakProgress = min(max((sessionDuration - 480) / 300, 0), 1)
            heatSoakMultiplier = 1.0 + 0.10 * soakProgress // Hasta +10% de enfriamiento sostenido preventivo
        } else {
            heatSoakMultiplier = 1.0
        }

        let effectivePreRamp = PredictiveCoolingPolicy.clampedRPM(
            is3DTranslation
                ? max(recommendedRPM * heatSoakMultiplier, minRPM + (maxRPM - minRPM) * 0.70)
                : recommendedRPM,
            minimumRPM: minRPM,
            maximumRPM: maxRPM
        )

        let explanation: String
        if is3DTranslation {
            if sessionDuration > 480 {
                explanation = "Modo Gamer / Emulación 3D (\(profile.displayName)): Compensación activa por saturación térmica continua."
            } else {
                explanation = "Modo Gamer / Emulación 3D activa (\(profile.displayName)): Pre-rampa inmediata para estabilidad gráfica Metal."
            }
        } else if thermalRegressor.sampleCount < 3 {
            explanation = "Perfil por aplicación; la regresión global aún está reuniendo muestras."
        } else if comboPartner != nil {
            explanation = "Regresión online + perfil térmico + efecto combinado de aplicaciones."
        } else {
            explanation = "Regresión online combinada con el perfil observado de esta aplicación."
        }

        let prediction = ThermalPrediction(
            bundleID: profile.id,
            appName: profile.displayName,
            recommendedPreRampRPM: effectivePreRamp,
            expectedPeakTemp: expectedPeak,
            predictionHorizon: AdaptiveObservationPolicy.predictionHorizon,
            confidence: effectiveConfidence,
            isComboEffect: comboPartner != nil,
            comboPartnerName: comboPartner?.displayName,
            observationCount: profile.observationCount,
            modelConfidence: thermalRegressor.confidence,
            explanation: explanation
        )
        activePrediction = prediction
        recordPredictionEventIfNeeded(prediction)
    }

    private func recordPredictionEventIfNeeded(_ prediction: ThermalPrediction) {
        guard prediction.shouldActNow else { return }
        let signature = "\(prediction.bundleID)|\(prediction.observationCount)|\(Int(prediction.recommendedPreRampRPM / 100))"
        guard signature != lastPredictionEventSignature else { return }
        lastPredictionEventSignature = signature
        appendTimelineEvent(LearningTimelineEvent(
            kind: .prediction,
            appName: prediction.appName,
            title: "Predicción preparada",
            detail: "Espera %@ °C · pre-rampa %d RPM · confianza %d %%".localized(
                String(format: "%.1f", prediction.expectedPeakTemp),
                prediction.recommendedPreRampRPM.safeInt,
                Int(prediction.confidence * 100)
            ),
            temperature: prediction.expectedPeakTemp,
            rpm: prediction.recommendedPreRampRPM,
            confidence: prediction.confidence
        ))
        saveToDisk()
    }

    /// Called only when the final smart-control decision is published. Events
    /// are bucketed and throttled so the timeline remains useful rather than
    /// becoming another high-frequency telemetry stream.
    func recordAppliedControl(
        appName: String?,
        profileName: String,
        targetRPM: Double,
        temperature: Double,
        confidence: Double,
        now: Date = Date()
    ) {
        let signature = "\(appName ?? "system")|\(profileName)|\(Int(targetRPM / 250))"
        guard signature != lastControlEventSignature || now.timeIntervalSince(lastControlEventDate) >= 10 * 60 else {
            return
        }
        lastControlEventSignature = signature
        lastControlEventDate = now
        appendTimelineEvent(LearningTimelineEvent(
            timestamp: now,
            kind: .control,
            appName: appName,
            title: "Decisión inteligente aplicada",
            detail: "%@ · objetivo %d RPM · confianza %d %%".localized(
                profileName.localized,
                targetRPM.safeInt,
                Int(min(max(confidence, 0), 1) * 100)
            ),
            temperature: temperature,
            rpm: targetRPM,
            confidence: confidence,
            profileName: profileName
        ))
        saveToDisk()
    }

    private func appendTimelineEvent(_ event: LearningTimelineEvent) {
        recentEvents.append(event)
        if recentEvents.count > 200 {
            recentEvents.removeFirst(recentEvents.count - 200)
        }
    }

    func forceShaderPreRamp(minRPM: Double, maxRPM: Double) {
        guard isEnabled, FanRPMRangePolicy.isValid(minimumRPM: minRPM, maximumRPM: maxRPM) else { return }
        let shaderRPM = minRPM + (maxRPM - minRPM) * 0.75
        activePrediction = ThermalPrediction(
            bundleID: "com.apple.metal.compiler",
            appName: "Compilador Metal (Shaders)",
            recommendedPreRampRPM: shaderRPM,
            expectedPeakTemp: 95.0,
            predictionHorizon: AdaptiveObservationPolicy.predictionHorizon,
            confidence: 0.90,
            isComboEffect: false,
            comboPartnerName: nil,
            observationCount: 5,
            modelConfidence: 0.90,
            explanation: "Compilación intensiva de shaders de Metal detectada: enfriamiento preventivo inmediato."
        )
    }

    nonisolated static func is3DTranslationLayer(bundleID: String, displayName: String) -> Bool {
        let lowerID = bundleID.lowercased()
        let lowerName = displayName.lowercased()
        return lowerID.contains("crossover") ||
               lowerID.contains("wineloader") ||
               lowerID.contains("parallels") ||
               lowerID.contains("whisky") ||
               lowerID.contains("wine") ||
               lowerID.contains("portingkit") ||
               lowerID.contains("steam") ||
               lowerID.contains("epicgames") ||
               lowerID.contains("retroarch") ||
               lowerID.contains("ppsspp") ||
               lowerID.contains("rpcs3") ||
               lowerID.contains("pcsx2") ||
               lowerID.contains("dolphin") ||
               lowerID.contains("ryujinx") ||
               lowerID.contains("unity") ||
               lowerID.contains("unreal") ||
               lowerID.contains("halocampaign") ||
               lowerID.contains("007firstlight") ||
               lowerID.contains("shadercommander") ||
               lowerID.contains("007sc") ||
               lowerID.contains("d3dmetal") ||
               lowerID.contains("dxmt") ||
               lowerID.contains("dxvk") ||
               lowerID.contains("gptk") ||
               lowerID.contains("gameportingtoolkit") ||
               lowerID.contains("heroic") ||
               lowerID.contains("shadermap") ||
               lowerID.contains("game") ||
               lowerName.contains("crossover") ||
               lowerName.contains("wine") ||
               lowerName.contains("steam") ||
               lowerName.contains("007") ||
               lowerName.contains("game")
    }

    private func trackPIDPerformance(currentTemp: Double, currentRPM: Double, maxRPM: Double) {
        if !pidTracker.isValid { pidTracker = PIDPerformanceTracker() }
        pidTracker.totalCycles = min(pidTracker.totalCycles + 1, PIDPerformanceTracker.maximumEvaluatedCycles)

        // 1. Subenfriamiento: temperatura alta (>85°C) y ventilador por debajo del 90%
        if currentTemp > 85.0 && currentRPM < (maxRPM * 0.9) {
            pidTracker.undershotCycles = min(pidTracker.undershotCycles + 1, pidTracker.totalCycles)
            // Subir ganancias
            pidTracker.kpBias = min(0.02, pidTracker.kpBias + 0.0005)
            pidTracker.kdBias = min(0.15, pidTracker.kdBias + 0.002)
        }

        // 2. Sobreenfriamiento: temperatura fría (<45°C) y ventilador muy alto (>3500 RPM)
        if currentTemp < 45.0 && currentRPM > 3500.0 {
            pidTracker.overshotCycles = min(pidTracker.overshotCycles + 1, pidTracker.totalCycles)
            // Bajar ganancias
            pidTracker.kpBias = max(-0.015, pidTracker.kpBias - 0.0002)
            pidTracker.kdBias = max(-0.05, pidTracker.kdBias - 0.001)
        }

        // 3. Rango térmico elevado (88-92°C) — aceleración térmica anticipada en Apple Silicon
        if currentTemp > 88.0 && currentTemp <= 92.0 {
            pidTracker.kpBias = min(0.02, pidTracker.kpBias + 0.0003)
            pidTracker.kdBias = min(0.15, pidTracker.kdBias + 0.001)
        }

        // 4. Evento crítico (>92°C)
        if currentTemp > 92.0 {
            pidTracker.criticalCycles = min(pidTracker.criticalCycles + 1, pidTracker.totalCycles)
            // Respuesta de choque: subir más kp y kd
            pidTracker.kpBias = min(0.02, pidTracker.kpBias + 0.001)
            pidTracker.kdBias = min(0.15, pidTracker.kdBias + 0.005)
        }

        // Notificar cambios de estado
        objectWillChange.send()

        // PID state changes on every evaluated cycle. Mark it dirty immediately
        // and schedule a bounded periodic write even when no app session ends.
        isDirty = true
        if pidTracker.totalCycles % 60 == 0 {
            saveToDisk()
        }
    }

    // MARK: - Persistencia

    private struct SavedData: Codable {
        let schemaVersion: Int
        let isEnabled: Bool
        let sortedProfiles: [AppThermalProfile]
        let pidTracker: PIDPerformanceTracker
        let thermalRegressor: OnlineThermalRegressor
        let recentEvents: [LearningTimelineEvent]

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, isEnabled, sortedProfiles, pidTracker, thermalRegressor, recentEvents
        }

        init(
            schemaVersion: Int = 3,
            isEnabled: Bool,
            sortedProfiles: [AppThermalProfile],
            pidTracker: PIDPerformanceTracker,
            thermalRegressor: OnlineThermalRegressor,
            recentEvents: [LearningTimelineEvent]
        ) {
            self.schemaVersion = schemaVersion
            self.isEnabled = isEnabled
            self.sortedProfiles = sortedProfiles
            self.pidTracker = pidTracker
            self.thermalRegressor = thermalRegressor
            self.recentEvents = recentEvents
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
            isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
            sortedProfiles = try container.decodeIfPresent([AppThermalProfile].self, forKey: .sortedProfiles) ?? []
            pidTracker = try container.decodeIfPresent(PIDPerformanceTracker.self, forKey: .pidTracker) ?? PIDPerformanceTracker()
            thermalRegressor = try container.decodeIfPresent(OnlineThermalRegressor.self, forKey: .thermalRegressor) ?? OnlineThermalRegressor()
            recentEvents = try container.decodeIfPresent([LearningTimelineEvent].self, forKey: .recentEvents) ?? []
        }
    }

    private enum PersistenceError: Error {
        case oversized
        case unsupportedSchema
    }

    private static let maximumPersistenceBytes = 5_000_000
    private var saveDebounceTask: Task<Void, Never>?
    private var isDirty = false
    private var replacesBackupAfterReset = false

    private func saveToDisk(immediate: Bool = false) {
        guard persistenceEnabled else { return }
        isDirty = true
        if immediate {
            flushPendingSave()
            return
        }

        guard saveDebounceTask == nil else { return }

        saveDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, self.isDirty else { return }
            self.saveDebounceTask = nil
            self.writeCurrentSnapshot()
        }
    }

    /// Synchronously flushes the small, size-bounded local model. This is used
    /// during sleep/termination so an eight-second debounce cannot lose data.
    func flushPendingSave() {
        neuralBrain.flushPendingSaves()
        guard isDirty else { return }
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        writeCurrentSnapshot()
    }

    private func writeCurrentSnapshot() {
        let data = SavedData(
            isEnabled: isEnabled,
            sortedProfiles: sortedProfiles,
            pidTracker: pidTracker,
            thermalRegressor: thermalRegressor,
            recentEvents: recentEvents
        )
        guard let encoded = try? JSONEncoder().encode(data) else { return }
        let url = saveURL
        do {
            // Preserve the last decodable generation before every replacement.
            // A corrupt primary never replaces a known-good backup.
            if !replacesBackupAfterReset,
               let previous = try? readSavedSnapshot(at: url),
               Self.isRecoverableSnapshot(previous.decoded) {
                try previous.data.write(to: backupURL, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
            }
            try encoded.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            if replacesBackupAfterReset || (try? readSavedSnapshot(at: backupURL)) == nil {
                try encoded.write(to: backupURL, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
            }
            replacesBackupAfterReset = false
            isDirty = false
            lastSavedAt = Date()
            hasLearningBackup = FileManager.default.fileExists(atPath: backupURL.path)
            persistenceIssue = nil
        } catch {
            isDirty = true
            persistenceIssue = "No se pudo guardar el aprendizaje local."
            AppLogger.learning.error("Could not save learning data: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func loadFromDisk() {
        let primaryURL = saveURL
        hasLearningBackup = FileManager.default.fileExists(atPath: backupURL.path)

        if FileManager.default.fileExists(atPath: primaryURL.path) {
            do {
                let decoded = try decodeSavedData(at: primaryURL)
                applySavedData(decoded)
                lastSavedAt = modificationDate(of: primaryURL)
                supplementWithBaselineIfNeeded()
                if decoded.schemaVersion < 3 {
                    saveToDisk(immediate: true)
                }
                return
            } catch {
                quarantinePrimaryFile()
                AppLogger.learning.error("Could not load primary learning data: \(error.localizedDescription, privacy: .private)")
            }
        }

        if FileManager.default.fileExists(atPath: backupURL.path) {
            do {
                let decoded = try decodeSavedData(at: backupURL)
                applySavedData(decoded)
                recoveredFromBackup = true
                persistenceIssue = "El archivo principal estaba dañado y se recuperó desde la copia de seguridad."
                appendTimelineEvent(LearningTimelineEvent(
                    kind: .recovery,
                    title: "Aprendizaje recuperado",
                    detail: "Se restauró automáticamente la última copia válida."
                ))
                supplementWithBaselineIfNeeded()
                isDirty = true
                writeCurrentSnapshot()
                return
            } catch {
                persistenceIssue = "No se pudo abrir el aprendizaje ni su copia de seguridad."
                AppLogger.learning.error("Could not load learning backup: \(error.localizedDescription, privacy: .private)")
            }
        }

        // Semilla inicial pre-entrenada con telemetría real (Apple Silicon M-Series) si no hay modelo local previo
        if let baseline = loadPretrainedBaseline() {
            applySavedData(baseline)
            isDirty = true
            writeCurrentSnapshot()
            AppLogger.learning.info("Initialized learning engine with pre-trained baseline (\(self.sortedProfiles.count) apps)")
        }
    }

    private func loadPretrainedBaseline() -> SavedData? {
        guard storageDirectoryOverride == nil else { return nil }
        if let bundledURL = Bundle.main.url(forResource: "learning_profiles", withExtension: "json"),
           let decoded = try? decodeSavedData(at: bundledURL) {
            return decoded
        }
        return nil
    }

    private func supplementWithBaselineIfNeeded() {
        guard let baseline = loadPretrainedBaseline() else { return }
        var updated = false
        var existingIDs = Set(sortedProfiles.map(\.id))

        for profile in baseline.sortedProfiles where Self.isValidProfile(profile) {
            if !existingIDs.contains(profile.id) {
                sortedProfiles.append(profile)
                existingIDs.insert(profile.id)
                updated = true
            }
        }

        if thermalRegressor.sampleCount == 0 && baseline.thermalRegressor.sampleCount > 0 {
            thermalRegressor = baseline.thermalRegressor
            updated = true
        }

        if updated {
            sortedProfiles.sort { $0.avgPeakTemp > $1.avgPeakTemp }
            isDirty = true
            writeCurrentSnapshot()
            AppLogger.learning.info("Supplemented local learning engine with pre-trained profiles (\(self.sortedProfiles.count) total)")
        }
    }

    private func decodeSavedData(at url: URL) throws -> SavedData {
        try readSavedSnapshot(at: url).decoded
    }

    private func readSavedSnapshot(at url: URL) throws -> (data: Data, decoded: SavedData) {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let fileSize = attributes[.size] as? NSNumber,
              fileSize.int64Value > 0,
              fileSize.int64Value <= Int64(Self.maximumPersistenceBytes) else {
            throw PersistenceError.oversized
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maximumPersistenceBytes + 1) ?? Data()
        guard !data.isEmpty, data.count <= Self.maximumPersistenceBytes else {
            throw PersistenceError.oversized
        }
        let decoded = try JSONDecoder().decode(SavedData.self, from: data)
        guard (1...3).contains(decoded.schemaVersion) else { throw PersistenceError.unsupportedSchema }
        return (data, decoded)
    }

    private func applySavedData(_ decoded: SavedData) {
        self.isEnabled = decoded.isEnabled
        preferences.set(decoded.isEnabled, forKey: "adaptiveLearningEnabled")
        // v1 shipped synthetic bootstrap profiles marked with a distant-past
        // date. They are deliberately removed so only real local sessions
        // can influence control decisions from schema v2 onward.
        self.sortedProfiles = Array(decoded.sortedProfiles.prefix(500)).filter {
            $0.lastSeen.timeIntervalSince1970 > 0 && Self.isValidProfile($0)
        }
        self.pidTracker = decoded.pidTracker.isValid ? decoded.pidTracker : PIDPerformanceTracker()
        self.thermalRegressor = decoded.thermalRegressor
        self.recentEvents = Array(decoded.recentEvents.suffix(200))
    }

    /// Loading still repairs legacy state; only complete usable snapshots
    /// may displace the previous recovery copy during normal rotation.
    private static func isRecoverableSnapshot(_ decoded: SavedData) -> Bool {
        decoded.pidTracker.isValid && decoded.sortedProfiles.count <= 500 &&
            decoded.sortedProfiles.allSatisfy {
                $0.lastSeen.timeIntervalSince1970 > 0 && isValidProfile($0)
            }
    }

    private func modificationDate(of url: URL) -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.modificationDate] as? Date
    }

    private func quarantinePrimaryFile() {
        guard FileManager.default.fileExists(atPath: saveURL.path) else { return }
        let quarantineURL = saveURL.deletingPathExtension().appendingPathExtension(
            "corrupt-\(Int(Date().timeIntervalSince1970)).json"
        )
        do {
            try FileManager.default.moveItem(at: saveURL, to: quarantineURL)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: quarantineURL.path)
        } catch {
            AppLogger.learning.error("Could not quarantine corrupt learning data: \(error.localizedDescription, privacy: .private)")
        }
    }

    private static func isValidProfile(_ profile: AppThermalProfile) -> Bool {
        let scalars = [
            profile.confidence,
            profile.avgPeakTemp,
            profile.recommendedPreRampRPM,
            profile.avgRPMNeeded,
            profile.avgTimeToHeat,
            profile.avgHeatingRate,
            profile.avgCPUUsage,
            profile.thermalSustainRatio
        ]
        return !profile.id.isEmpty && profile.id.utf8.count <= 255 &&
            !profile.displayName.isEmpty && profile.displayName.utf8.count <= 200 &&
            profile.observationCount > 0 && profile.observationCount <= 1_000_000 &&
            scalars.allSatisfy(\.isFinite) &&
            (0...1).contains(profile.confidence) &&
            (5...115).contains(profile.avgPeakTemp) &&
            (0...SMCKit.maximumSupportedFanRPM).contains(profile.recommendedPreRampRPM) &&
            (0...SMCKit.maximumSupportedFanRPM).contains(profile.avgRPMNeeded) &&
            (15...86_400).contains(profile.avgTimeToHeat) &&
            (0...440).contains(profile.avgHeatingRate) &&
            (0...1).contains(profile.avgCPUUsage) &&
            (0...1).contains(profile.thermalSustainRatio) &&
            profile.lastSeen.timeIntervalSince1970.isFinite &&
            profile.comboMultipliers.count <= 100 &&
            profile.comboMultipliers.allSatisfy { !$0.key.isEmpty && $0.key.utf8.count <= 255 && (1...1.5).contains($0.value) } &&
            profile.heatingByHourOfDay.count <= 24 &&
            profile.heatingByHourOfDay.allSatisfy { (0..<24).contains($0.key) && (0...440).contains($0.value) }
    }
}

// MARK: - Exportar e importar perfiles locales

extension AdaptiveLearningEngine {

    struct ExportableBundle: Codable {
        let exportDate: Date
        let appVersion: String
        let macModel: String
        let profileCount: Int
        let profiles: [AppThermalProfile]
        let thermalRegressor: OnlineThermalRegressor?
    }

    enum ImportMergeMode {
        case alwaysOverwrite   // Sobreescribe todo lo importado
        case keepMostLearned   // Mantiene el que tenga más observaciones
        case onlyMissingApps   // Solo importa apps sin perfil previo
    }

    func exportAsJSON() -> String? {
        let macModel = SystemHardware.sysctlString("hw.model") ?? "Apple Silicon"

        let bundle = ExportableBundle(
            exportDate:   Date(),
            appVersion:   AppMetadata.version,
            macModel:     macModel,
            profileCount: sortedProfiles.count,
            profiles:     sortedProfiles,
            thermalRegressor: thermalRegressor
        )

        guard let data = try? JSONEncoder().encode(bundle),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return json
    }

    @discardableResult
    func importFromJSON(
        _ json: String,
        mode: ImportMergeMode = .keepMostLearned
    ) -> (imported: Int, skipped: Int) {
        guard let data = json.data(using: .utf8),
              data.count <= 5_000_000,
              let bundle = try? JSONDecoder().decode(ExportableBundle.self, from: data),
              bundle.profiles.count <= 500
        else {
            AppLogger.learning.error("Rejected invalid learning-profile import")
            return (0, 0)
        }

        var imported = 0, skipped = 0

        for incoming in bundle.profiles {
            guard Self.isValidProfile(incoming) else {
                skipped += 1
                continue
            }
            let existing = sortedProfiles.first(where: { $0.id == incoming.id })

            let shouldImport: Bool
            switch mode {
            case .alwaysOverwrite:
                shouldImport = true
            case .keepMostLearned:
                shouldImport = (existing?.observationCount ?? 0) < incoming.observationCount
            case .onlyMissingApps:
                shouldImport = existing == nil
            }

            if shouldImport {
                if let idx = sortedProfiles.firstIndex(where: { $0.id == incoming.id }) {
                    sortedProfiles[idx] = incoming
                } else {
                    guard sortedProfiles.count < 500 else { skipped += 1; continue }
                    sortedProfiles.append(incoming)
                }
                imported += 1
            } else {
                skipped += 1
            }
        }

        if imported > 0 {
            sortedProfiles.sort { $0.avgPeakTemp > $1.avgPeakTemp }
            if let incomingModel = bundle.thermalRegressor,
               incomingModel.sampleCount > thermalRegressor.sampleCount {
                thermalRegressor = incomingModel
            }
            saveToDisk(immediate: true)
        }

        AppLogger.learning.info("Imported \(imported) local profiles; skipped \(skipped)")
        return (imported, skipped)
    }

    func exportToFile() {
        guard let json = exportAsJSON() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "VentiladorMacOS_Profiles.json"
        panel.allowedContentTypes  = [.json]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            try? json.write(to: url, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    func importFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.begin { [weak self] response in
            guard response == .OK,
                  let url = panel.url,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = (attrs[.size] as? NSNumber)?.int64Value,
                  size > 0 && size <= 5_000_000,
                  let json = try? String(contentsOf: url, encoding: .utf8)
            else { return }
            Task { @MainActor [weak self] in
                self?.importFromJSON(json, mode: .keepMostLearned)
            }
        }
    }
}
